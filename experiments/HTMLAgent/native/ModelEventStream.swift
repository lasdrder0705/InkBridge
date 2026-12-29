import Foundation

// 只解析已收齐的 SSE 数据行。网络层可以在任意 UTF-8 字节处拆包。
// 分字段保留增量，用于检查分散在不同事件、被其他选择或工具交错的认证信息。
struct ModelEventStream {
    private typealias Packet = [String: Any]
    var display: ModelStreamDisplay?
    let provider: ModelProvider
    private let credential: ModelCredentialCheck
    private var unsafeEvent=false
    var rejected: Bool { unsafeEvent || display?.rejected==true }
    init(provider:ModelProvider,credential:ModelCredentialCheck,display:ModelStreamDisplay?) {
        self.provider=provider
        self.credential=credential
        self.display=display
    }

    private var lineStart=0
    private var scanned=0
    private var multiline=Data()
    private(set) var outputBytes=0
    private(set) var fields=[String:String]()
    private(set) var isEventStream=false
    private var firstLine=true
    private var event: String?
    private var ended=false
    private var blocks=[Int:String]()
    private var finishedCandidates=Set<Int>()
    private var googleCalls=0

    private mutating func stop() {
        ended=true
        display?.stop()
    }

    mutating func consume(_ data: Data, final: Bool = false) {
        for end in scanned..<data.count where data[end]==10 || data[end]==13 {
            if !(data[end]==10 && end>0 && data[end-1]==13) {readLine(data[lineStart..<end])}
            lineStart=end+1
        }
        scanned=data.count
        if final {
            if lineStart<scanned {readLine(data[lineStart..<scanned])}
            finishEvent()
        }
    }

    private mutating func readLine(_ line: Data) {
        if line.isEmpty {finishEvent(); return}
        let row = firstLine ? line.drop(while:{ [9,32,0xef,0xbb,0xbf].contains($0) }) : line
        firstLine=false
        if row.starts(with:"event:".utf8) {
            event=String(decoding:row.dropFirst(6),as:UTF8.self).trimmingCharacters(in:.whitespaces)
            if event?.hasPrefix("error")==true {stop()}
            return
        }
        guard row.starts(with:"data:".utf8) else {return}
        isEventStream=true
        let body=row.dropFirst(5)
        // 兼容部分代理只用一个换行分隔连续的 JSON 事件。
        if multiline.isEmpty, decode(body) {return}
        multiline.append(body)
        multiline.append(10)
        if body.last(where:{$0 != 32 && $0 != 9}) == 125,decode(multiline) {
            multiline.removeAll(keepingCapacity:false)
        }
    }

    private mutating func finishEvent() {
        defer {event=nil}
        guard !multiline.isEmpty else {return}
        if !decode(multiline) {stop()}
        multiline.removeAll(keepingCapacity:false)
    }

    private mutating func decode(_ raw:Data) -> Bool {
        if raw.drop(while:{$0==32 || $0==9}).starts(with:"[DONE]".utf8) {stop();return true}
        guard let packet=try? JSONSerialization.jsonObject(with:raw) as? Packet else {return false}
        defer {event=nil}
        // A completed snapshot (including arguments encoded as a JSON string)
        // may have no corresponding delta. Inspect escapes even after a stop.
        if !credential.key.isEmpty,raw.contains(0x5C),credential.scan(packet,inspectArguments:true) {
            unsafeEvent=true
            stop()
            return true
        }
        if let error=packet["error"], !(error is NSNull) {stop()}
        switch provider {
        case .openai,.deepseek,.alibaba:
            chat(packet)
        case .responses,.anthropic,.google:
            guard !ended else {return true}
            let kind=packet["type"] as? String
            if kind=="error" || (event != nil && event != "message" && kind != nil && kind != event) {
                stop()
                return true
            }
            let type=kind ?? event ?? ""
            if provider == .responses {responses(packet,type)}
            else if provider == .anthropic {anthropic(packet,type)}
            else if type.isEmpty || type=="message" {google(packet)}
        default: break
        }
        return true
    }

    private mutating func chat(_ packet:Packet) {
        for (position,choice) in (packet["choices"] as? [[String:Any]] ?? []).enumerated() {
            let id=String(choice["index"] as? Int ?? position)
            let delta=choice["delta"] as? [String:Any] ?? choice["message"] as? [String:Any] ?? [:]
            if id=="0" {
                let reason=choice["finish_reason"] as? String
                if reason == nil || reason=="stop" || reason=="tool_calls" {display?.consume(delta)}
                if reason != nil {display?.stop()}
            }
            func add(_ channel:String,_ value:Any?,count:Bool=true) {
                record(id+channel,value,count:count)
            }
            for field in ["content","reasoning_content","reasoning","refusal"] {add(field,delta[field])}
            for (i,item) in (delta["reasoning_details"] as? [[String:Any]] ?? []).enumerated() {
                let index=item["index"] as? Int ?? i
                for field in ["text","summary"] {add("detail\(index).\(field)",item[field])}
            }
            for (i,call) in (delta["tool_calls"] as? [[String:Any]] ?? []).enumerated() {
                let index=call["index"] as? Int ?? i
                let function=call["function"] as? [String:Any]
                add("tool\(index).id",call["id"],count:false)
                add("tool\(index).name",function?["name"],count:false)
                add("tool\(index).arguments",function?["arguments"])
            }
        }
    }

    // Fields stay native. The display channel only receives the selected
    // text or a known-writing-tool flag. It never supplies arguments to the SDK.
    private mutating func record(_ key:String,_ value:Any?,count:Bool=true) {
        guard let value=value as? String,!value.isEmpty else {return}
        fields[key,default:""].append(value)
        if count {outputBytes+=value.utf8.count}
    }

    private mutating func arguments(_ key:String,_ args:Packet) {
        guard let data=try? JSONSerialization.data(withJSONObject:args,options:.withoutEscapingSlashes) else {return}
        record(key+".arguments",String(decoding:data,as:UTF8.self))
    }

    private mutating func responses(_ packet:Packet,_ type:String) {
        let item=packet["item"] as? Packet
        let id=(packet["output_index"] as? Int).map(String.init) ??
            (packet["item_id"] as? String ?? item?["id"] as? String ?? "0")
        let key="call\(id).arguments"
        let delta=packet["delta"]
        switch type {
        case "response.reasoning_summary_text.delta":
            record("summary",delta)
            display?.consume(reasoning:delta,summary:true)
        case "response.output_text.delta":
            record("text",delta)
            display?.consume(text:delta)
        case "response.output_item.added","response.output_item.done":
            guard item?["type"] as? String=="function_call" else {return}
            display?.consume(tool:item?["name"])
            if fields[key]==nil {record(key,item?["arguments"])}
        case "response.function_call_arguments.delta":
            record(key,delta)
        case "response.function_call_arguments.done":
            if fields[key]==nil {record(key,packet["arguments"])}
        case "response.completed","response.failed","response.cancelled","response.incomplete":
            stop()
        default: break
        }
    }

    private mutating func anthropic(_ packet:Packet,_ type:String) {
        let delta=packet["delta"] as? Packet
        if type=="message_stop" || (type=="message_delta" && delta?["stop_reason"] is String) {
            stop()
            return
        }
        guard let index=packet["index"] as? Int,index>=0 else {return}
        let key="block\(index)"
        switch type {
        case "content_block_start":
            guard blocks[index]==nil,let block=packet["content_block"] as? Packet,
                  let kind=block["type"] as? String else {return}
            blocks[index]=kind
            switch kind {
            case "thinking":
                record("thinking",block["thinking"])
                display?.consume(reasoning:block["thinking"])
            case "text":
                record("text",block["text"])
                display?.consume(text:block["text"])
            case "tool_use","mcp_tool_use","server_tool_use":
                if kind=="tool_use" {display?.consume(tool:block["name"])}
                if let input=block["input"] as? Packet,!input.isEmpty {arguments(key,input)}
            default: break
            }
        case "content_block_delta":
            guard let kind=blocks[index],let delta else {return}
            switch (kind,delta["type"] as? String) {
            case ("thinking","thinking_delta"):
                record("thinking",delta["thinking"])
                display?.consume(reasoning:delta["thinking"])
            case ("text","text_delta"):
                record("text",delta["text"])
                display?.consume(text:delta["text"])
            case ("tool_use","input_json_delta"),("mcp_tool_use","input_json_delta"),("server_tool_use","input_json_delta"):
                record(key+".arguments",delta["partial_json"])
            case ("thinking","signature_delta"),("compaction","signature_delta"):
                record(key+".signature",delta["signature"],count:false)
            default: break
            }
        case "content_block_stop": blocks[index]=nil
        default: break
        }
    }

    private mutating func google(_ packet:Packet) {
        if let reason=(packet["promptFeedback"] as? Packet)?["blockReason"] as? String,
           !reason.isEmpty,reason != "BLOCK_REASON_UNSPECIFIED" {stop();return}
        for (position,candidate) in (packet["candidates"] as? [Packet] ?? []).enumerated() {
            guard let index=(candidate["index"]==nil ? position : candidate["index"] as? Int),
                  index>=0,!finishedCandidates.contains(index) else {continue}
            if let finish=candidate["finishReason"] as? String {
                finishedCandidates.insert(index)
                if finish != "STOP" {continue}
            }
            guard let content=candidate["content"] as? Packet,
                  content["role"]==nil || content["role"] as? String=="model" else {continue}
            for part in content["parts"] as? [Packet] ?? [] {
                if let call=part["functionCall"] as? Packet {
                    if index==0 {display?.consume(tool:call["name"])}
                    if let args=call["args"] as? Packet {
                        googleCalls+=1
                        arguments("call\(googleCalls)",args)
                    }
                } else if let text=part["text"] as? String,
                          part["thought"]==nil || part["thought"] is Bool,
                          part.keys.allSatisfy({["text","thought","thoughtSignature","thought_signature"].contains($0)}) {
                    let thought=part["thought"] as? Bool == true
                    record(thought ? "\(index).summary" : "\(index).text",text)
                    if index==0 {
                        if thought {display?.consume(reasoning:text,summary:true)}
                        else {display?.consume(text:text)}
                    }
                }
            }
        }
    }
}
