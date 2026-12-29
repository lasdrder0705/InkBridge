import Foundation

struct CatalogError: LocalizedError {
    let errorDescription: String?
    init(_ message:String) {errorDescription=message}
    init(status:Int) {
        switch status {
        case 401: self.init("认证失败，请核对密钥和认证方式。")
        case 403: self.init("没有列出模型的权限。仍可填写有调用权限的模型 ID。")
        case 404,405,501: self.init("服务没有提供这个模型目录，可调整列表路径或手填模型 ID。")
        case 429: self.init("查询过于频繁或额度不足，请稍后刷新。")
        case 500...599: self.init("模型服务暂时不可用，请稍后刷新。")
        default: self.init("模型列表请求失败（HTTP \(status)）。可检查协议或手填模型 ID。")
        }
    }
}

// Only IDs, short labels and explicit tool capabilities cross back into the editor.
// Never forward provider URLs, error pages, credentials or a whole response to the UI.
struct ModelCatalog {
    let service:ModelConnection
    private(set) var items=[[String:Any]]()
    private(set) var skipped=0
    private(set) var truncated=false
    private var ids=Set<String>()
    private var cursors=Set<String>()
    private var cursor:String?
    private var pages=0
    private var received=0

    init(_ service:ModelConnection) {self.service=service}

    func request() throws -> URLRequest {
        var query=[URLQueryItem]()
        func pair(_ name:String,_ value:String) {query.append(URLQueryItem(name:name,value:value))}
        switch service.provider {
        case .google: pair("pageSize","100"); if let cursor {pair("pageToken",cursor)}
        case .cohere: pair("page_size","100"); if let cursor {pair("page_token",cursor)}
        case .anthropic: pair("limit","100"); if let cursor {pair("after_id",cursor)}
        default: if let cursor {pair("after",cursor)}
        }
        return try service.request(path:service.listPath,query:query,method:"GET")
    }

    mutating func consume(_ text:String) throws -> Bool {
        guard let response=try? JSONSerialization.jsonObject(with:Data(text.utf8)) else {
            throw CatalogError("地址没有返回模型列表，请确认接口地址和协议。")
        }
        let root=response as? [String:Any] ?? [:]
        var rows=response as? [Any]
        let nested=(root["data"] as? [String:Any]) ?? (root["output"] as? [String:Any]) ?? [:]
        for k in ["data","models","modelSummaries","items","results","value","list"] where rows==nil {
            rows=root[k] as? [Any] ?? nested[k] as? [Any]
        }
        guard let entries=rows else { throw CatalogError("目录格式无法识别，可改用手动填写模型 ID。") }
        pages+=1
        received+=text.utf8.count
        for item in entries {
            guard items.count<4000 else {truncated=true; break}
            let row=item as? [String:Any] ?? [:]
            var id=item as? String
            for field in ["id","modelId","model_id","model","name","key"] where id==nil {id=row[field] as? String}
            guard var value=id?.trimmingCharacters(in:.whitespacesAndNewlines) else {skipped+=1;continue}
            if service.provider == .google && value.hasPrefix("models/") {value=String(value.dropFirst(7))}
            guard service.provider.accepts(value) else {skipped+=1;continue}
            let methods=row["supportedGenerationMethods"] as? [String] ?? row["supportedActions"] as? [String]
            if let methods,!methods.isEmpty,!methods.contains("generateContent"), service.provider == .google {skipped+=1;continue}
            if let endpoints=row["endpoints"] as? [String],service.provider == .cohere,!endpoints.contains("chat") {skipped+=1;continue}
            let kind=(row["type"] as? String ?? "").lowercased()
            if ["embedding","embeddings","rerank","moderation","image","speech","audio"].contains(kind) {skipped+=1;continue}
            let family=value.split(separator:"/").last?.lowercased() ?? ""
            if ["text-embedding-","whisper-","dall-e-","tts-","omni-moderation-","text-moderation-","gpt-image-","realtime-"].contains(where:family.hasPrefix) {
                skipped+=1;continue
            }
            if let modes=row["outputModalities"] as? [String],!modes.isEmpty,!modes.contains("TEXT") {skipped+=1;continue}
            guard ids.insert(value).inserted else {continue}
            var label=""
            for attr in ["display_name","displayName","modelName","name","owned_by","publisher"] {
                if let name=row[attr] as? String, name != value, name != "models/"+value, !name.isEmpty {
                    label=String(name.prefix(90)).components(separatedBy:.controlCharacters).joined(separator:" ");break
                }
            }
            let capabilities=row["capabilities"] as? [String:Any] ?? [:]
            var tool=capabilities["function_calling"] as? Bool ?? capabilities["tools"] as? Bool ?? row["supports_tools"] as? Bool
            if let params=row["supported_parameters"] as? [String],!params.isEmpty {tool=params.contains("tools")}
            if let features=row["capabilities"] as? [String],features.contains("tools") {tool=true}
            var info:[String:Any]=["id":value,"label":label,"tools":tool.map{$0 ? "yes" : "no"} ?? "unknown"]
            let architecture=row["architecture"] as? [String:Any]
            let input=architecture?["input_modalities"] as? [String] ?? row["inputModalities"] as? [String] ?? row["input_modalities"] as? [String]
            if let input,!input.isEmpty {info["vision"]=input.contains(where:{$0.lowercased()=="image"})}
            if let vision=capabilities["vision"] as? Bool ?? row["supports_vision"] as? Bool {info["vision"]=vision}
            for key in ["context_length","context_window","inputTokenLimit","max_input_tokens","max_context_length"] {
                if let n=row[key] as? Int,(1024...16_777_216).contains(n) {info["context"]=n;break}
            }
            if let supported=row["supported_parameters"] as? [String],supported.contains("reasoning") {
                info["reasoning"]="nested"
            } else if (row["supported_parameters"] as? [String])?.contains("reasoning_effort")==true {
                info["reasoning"]="effort"
            }
            items.append(info)
        }
        var next=(root["nextPageToken"] as? String) ?? (root["next_page_token"] as? String)
        if root["has_more"] as? Bool==true {
            next=(root["last_id"] as? String) ?? (entries.last as? [String:Any])?["id"] as? String
            if next==nil {truncated=true}
        }
        guard let next, !next.isEmpty else {return false}
        guard !truncated, !entries.isEmpty, pages<12, received<10*1024*1024,
              next.utf8.count<=2048, cursors.insert(next).inserted else {truncated=true;return false}
        cursor=next
        return true
    }

    var response: [String:Any] {
        ["models":items,"skipped":skipped,"partial":truncated,"service":service.fields]
    }
}
