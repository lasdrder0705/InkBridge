import Foundation

enum ModelProvider: String, CaseIterable {
    case openai, responses, anthropic, google, ollama, cohere, bedrock, deepseek, alibaba, mistral

    var defaultBase: String {
        switch self {
        case .openai, .responses: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .google: return "https://generativelanguage.googleapis.com/v1beta"
        case .ollama: return "http://127.0.0.1:11434/api"
        case .cohere: return "https://api.cohere.com/v2"
        case .bedrock: return "https://bedrock-runtime.us-east-1.amazonaws.com"
        case .deepseek: return "https://api.deepseek.com"
        case .alibaba: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .mistral: return "https://api.mistral.ai/v1"
        }
    }
    var defaultAuth: ModelAuth {
        switch self {
        case .anthropic: return .anthropic
        case .google: return .google
        default: return .bearer
        }
    }
    var defaultPrefix: String {
        switch self {
        case .google: return "/v1beta"
        case .ollama: return "/api"
        case .cohere: return "/v2"
        case .deepseek, .bedrock: return ""
        case .alibaba: return "/compatible-mode/v1"
        default: return "/v1"
        }
    }
    var route: String {
        switch self {
        case .responses: return "/responses"
        case .anthropic: return "/messages"
        case .google: return "/models/{model}:generateContent"
        case .ollama, .cohere: return "/chat"
        case .bedrock: return "/model/{model}/converse"
        default: return "/chat/completions"
        }
    }
    var hasModelInPath: Bool { self == .google || self == .bedrock }
    func accepts(_ value:String) -> Bool {
        guard !value.isEmpty, value.utf8.count<=256, !value.contains(".."),
              value.unicodeScalars.allSatisfy({ !$0.properties.isWhitespace && !CharacterSet.controlCharacters.contains($0) }) else {return false}
        if self == .google || self == .bedrock {
            return value.first?.isLetter == true || value.first?.isNumber == true
                ? value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || (self == .bedrock ? "._-:" : "._-").contains($0)) }) : false
        }
        return !value.contains(where: {"\"<>{}\\?#".contains($0)})
    }
}

enum ModelAuth: String {
    case bearer, anthropic, google, azure, raw, none
    func apply(_ key:String,to request:inout URLRequest) {
        guard !key.isEmpty else {return}
        switch self {
        case .bearer: request.setValue("Bearer "+key,forHTTPHeaderField:"Authorization")
        case .raw: request.setValue(key,forHTTPHeaderField:"Authorization")
        case .anthropic: request.setValue(key,forHTTPHeaderField:"x-api-key")
        case .google: request.setValue(key,forHTTPHeaderField:"x-goog-api-key")
        case .azure: request.setValue(key,forHTTPHeaderField:"api-key")
        case .none: break
        }
    }
}

// No endpoint in a model response is followed. Only the UI-supplied origin is used.
struct ModelConnection {
    let provider: ModelProvider
    let auth: ModelAuth
    let authName: String
    let origin: String
    let prefix: String
    let key: String
    let modelPath: String
    let listPath: String
    let apiVersion: String
    let customPrefix: Bool
    let generationOverride: String
    let listOverride: String
    let explicitDeployment: String?
    let local: Bool
    var baseURL: String {
        origin+prefix+(apiVersion.isEmpty ? "" : "?api-version="+apiVersion)
    }
    var fields: [String:Any] {
        var result: [String:Any]=["provider":provider.rawValue,"baseURL":baseURL,"hasKey":!key.isEmpty]
        if prefix.isEmpty && !provider.defaultPrefix.isEmpty {result["root"]=true}
        if authName != "auto" {result["auth"]=authName}
        if !generationOverride.isEmpty {result["generationPath"]=generationOverride}
        if !listOverride.isEmpty {result["modelsPath"]=listOverride}
        return result
    }
    init(_ settings:[String:Any], previous:ModelConnection?, useRoot:Bool=false) throws {
        func string(_ name:String, default fallback:String="") throws -> String {
            if settings[name]==nil {return fallback}
            guard let value=settings[name] as? String else {throw ModelGatewayError.configuration}
            return value.trimmingCharacters(in:.whitespaces)
        }
        guard let service=ModelProvider(rawValue:try string("provider")) else {throw ModelGatewayError.configuration}
        let input=try string("baseURL")
        let raw=input.isEmpty ? service.defaultBase : input
        guard raw.utf8.count<=2048, !raw.contains("%"), !raw.contains("\\"),
              let parts=URLComponents(string:raw,encodingInvalidCharacters:false),
              let scheme=parts.scheme?.lowercased(), let host=parts.host?.lowercased(), !host.isEmpty,
              parts.user==nil, parts.password==nil, parts.fragment==nil,
              parts.port.map({(1...65535).contains($0)}) ?? true,
              host.allSatisfy({$0.isASCII && ($0.isLetter || $0.isNumber || ".-:[]".contains($0))})
        else {throw ModelGatewayError.address}
        let version=parts.queryItems?.first?.value ?? ""
        if parts.query != nil {
            guard parts.queryItems?.count==1,parts.queryItems?.first?.name=="api-version",!version.isEmpty,version.count<=48,
                  version.allSatisfy({$0.isASCII && ($0.isNumber || $0.isLetter || "-.".contains($0))})
            else {throw ModelGatewayError.address}
        }
        let authority=host+(parts.port.map{":\($0)"} ?? "")
        let supplied=raw.dropFirst(scheme.count+3).prefix(while:{$0 != "/" && $0 != "?"})
        guard supplied.lowercased()==authority else {throw ModelGatewayError.address}
        let origin="\(scheme)://\(authority)"
        let bytes=host.split(separator:".",omittingEmptySubsequences:false)
        let ip=bytes.compactMap { part->Int? in
            guard let x=UInt8(part),String(x)==part else {return nil}
            return Int(x)
        }
        let v4=ip.count==4 && bytes.count==4
        let loopback=(v4 && ip[0]==127) || host=="[::1]" || host=="localhost"
        let lan=host.hasSuffix(".local") || (v4 && (ip[0]==10 || (ip[0]==192 && ip[1]==168) || (ip[0]==172 && (16...31).contains(ip[1]))))
        guard scheme=="https" || (scheme=="http" && (loopback || lan)) else {throw ModelGatewayError.address}
        let nativeAzure=host.hasSuffix(".openai.azure.com") || host.hasSuffix(".services.ai.azure.com")
        let authName=try string("auth",default:"auto")
        guard let auth=authName=="auto" ? (nativeAzure ? ModelAuth.azure : service.defaultAuth) : ModelAuth(rawValue:authName)
        else {throw ModelGatewayError.configuration}
        if scheme=="http" && lan && auth != .none {throw ModelGatewayError.lan}

        let generate=try string("generationPath")
        let list=try string("modelsPath")
        let keepRoot=settings["root"] as? Bool==true || useRoot
        func validPath(_ value:String, placeholder:Bool=false) -> Bool {
            let path=placeholder ? value.replacingOccurrences(of:"{model}",with:"model") : value
            return path.isEmpty || (path.hasPrefix("/") && path.utf8.count<=1536 && !path.contains("//") &&
                !path.split(separator:"/").contains(where:{$0=="." || $0==".."}) &&
                path.allSatisfy({$0.isASCII && ($0.isLetter || $0.isNumber || "/._~-:+".contains($0))}))
        }
        var path=parts.percentEncodedPath
        guard validPath(path),validPath(generate,placeholder:true),validPath(list) else {throw ModelGatewayError.address}
        while path.hasSuffix("/") {path.removeLast()}
        let infer=path.isEmpty && !keepRoot
        let suffix=service.route
        if infer {
            if nativeAzure {path="/openai/v1"}
            else {path=service.defaultPrefix}
        } else if !service.hasModelInPath && path.hasSuffix(suffix) {
            path.removeLast(suffix.count)
        } else if service.hasModelInPath {
            let tokens=suffix.components(separatedBy:"{model}")
            if let range=path.range(of:tokens[0],options:.backwards),path.hasSuffix(tokens[1]) {
                let id=String(path[range.upperBound...].dropLast(tokens[1].count))
                guard service.accepts(id) else {throw ModelGatewayError.configuration}
                path=String(path[..<range.lowerBound])
            }
        }
        if path.hasSuffix("/models") {path.removeLast("/models".count)}
        if service == .ollama && path.hasSuffix("/tags") {path.removeLast("/tags".count)}
        if service == .cohere && path=="/v1" {path="/v2"}
        let modelPath=generate.isEmpty ? path+suffix : generate
        let listPath:String
        var deployment:String?
        if let r=path.range(of:"/openai/deployments/",options:.backwards) {
            let id=String(path[r.upperBound...])
            if !id.isEmpty && !id.contains("/") {deployment=id}
        }
        if !list.isEmpty {listPath=list}
        else if let r=path.range(of:"/openai/deployments/",options:.backwards) {listPath=String(path[..<r.lowerBound])+"/openai/models"}
        else if service == .ollama {listPath=path+"/tags"}
        else if service == .bedrock {listPath=path+"/foundation-models"}
        else if service == .cohere && path.hasSuffix("/v2") {listPath=String(path.dropLast(3))+"/v1/models"}
        else {listPath=path+"/models"}
        guard validPath(modelPath,placeholder:true),validPath(listPath),modelPath != listPath,
              !service.hasModelInPath || modelPath.contains("{model}") else {throw ModelGatewayError.address}
        let same=previous?.provider==service && previous?.origin==origin && previous?.auth==auth &&
            previous?.modelPath==modelPath && previous?.listPath==listPath && previous?.apiVersion==version
        var secret = settings["key"]==nil && same ? (previous?.key ?? "") : try string("key")
        if !same, let old=previous, !secret.isEmpty, secret==old.key, old.origin != origin {
            secret=""
            if !loopback {throw ModelGatewayError.reusedKey}
        }
        guard secret.utf8.count<=4096, secret.utf8.allSatisfy({(33...126).contains($0)}) else {throw ModelGatewayError.invalidKey}
        if auth == .none {
            guard secret.isEmpty else {throw ModelGatewayError.invalidKey}
        } else if secret.isEmpty && !(loopback && (service == .openai || service == .ollama || service == .responses)) {
            throw ModelGatewayError.missingKey
        }
        for value in [secret,previous?.key ?? ""] where value.count>=6 {
            if [origin,path,modelPath,listPath,version].contains(where:{$0.contains(value)}) {throw ModelGatewayError.configuration}
        }
        self.provider=service
        self.auth=auth
        self.authName=authName
        self.origin=origin
        self.prefix=path
        self.key=secret
        self.apiVersion=version
        self.modelPath=modelPath
        self.listPath=listPath
        self.customPrefix=infer && !path.isEmpty && list.isEmpty && generate.isEmpty && !nativeAzure
        self.generationOverride=generate
        self.listOverride=list
        self.explicitDeployment=deployment
        self.local=loopback || lan
    }

    func request(path:String, query:[URLQueryItem]=[], method:String) throws -> URLRequest {
        guard path.hasPrefix("/") && !path.contains("//"),
              var parts=URLComponents(string:origin+path,encodingInvalidCharacters:false) else {throw ModelGatewayError.address}
        let items=query+(apiVersion.isEmpty ? [] : [URLQueryItem(name:"api-version",value:apiVersion)])
        if !items.isEmpty { parts.queryItems=items }
        guard let url=parts.url, url.absoluteString.hasPrefix(origin+"/") else {throw ModelGatewayError.address}
        // POST 设 150 秒空闲超时防长期挂死；URLSession 的 resource 超时保持默认以支持健康长流。
        let timeout: TimeInterval = method == "POST" ? 150 : 15
        var request=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalAndRemoteCacheData,timeoutInterval:timeout)
        request.httpMethod=method
        request.httpShouldHandleCookies=false
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        if provider == .anthropic {request.setValue("2023-06-01",forHTTPHeaderField:"anthropic-version")}
        auth.apply(key,to:&request)
        return request
    }
}

struct ModelConfiguration {
    let service: ModelConnection
    let model: String
    var fields:[String:Any] { service.fields.merging(["model":model]){$1} }
    init(_ params:[String:Any], previous:ModelConfiguration?) throws {
        let next=try ModelConnection(params,previous:previous?.service)
        guard let model=params["model"] as? String, next.provider.accepts(model) else {throw ModelGatewayError.configuration}
        for secret in [next.key,previous?.service.key ?? ""] where !secret.isEmpty {
            guard secret != model && !(secret.count>=6 && model.contains(secret)) else {throw ModelGatewayError.configuration}
        }
        if let id=next.explicitDeployment, id != model {throw ModelGatewayError.deployment}
        if next.modelPath.contains("{model}") && !model.allSatisfy({$0.isASCII && ($0.isNumber || $0.isLetter || "._-:".contains($0))}) {
            throw ModelGatewayError.configuration
        }
        self.service=next
        self.model=model
    }
    func makeRequest(_ text:String) throws -> URLRequest {
        let limit=4*1024*1024
        guard text.utf8.count<=limit else {throw ModelGatewayError.requestSize}
        guard var body=try? JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any],
              (service.provider.hasModelInPath && body["model"]==nil) || (body["model"] as? String)==model
        else {throw ModelGatewayError.body}
        let streaming=body["stream"] as? Bool == true
        var path=service.modelPath.replacingOccurrences(of:"{model}",with:model)
        var query=[URLQueryItem]()
        // The Gemini API selects SSE by RPC method and response format.
        // Keep the configured origin, model, auth, prefix and any API version.
        if service.provider == .google, streaming {
            guard service.generationOverride.isEmpty, path.hasSuffix(":generateContent") else {throw ModelGatewayError.body}
            path=String(path.dropLast(":generateContent".count))+":streamGenerateContent"
            guard path != service.listPath else {throw ModelGatewayError.address}
            query=[URLQueryItem(name:"alt",value:"sse")]
            body.removeValue(forKey:"stream")
        }
        guard let data=try? JSONSerialization.data(withJSONObject:body,options:[.withoutEscapingSlashes]) else {throw ModelGatewayError.body}
        guard data.count<=limit else {throw ModelGatewayError.requestSize}
        var request=try service.request(path:path,query:query,method:"POST")
        request.httpBody=data
        if streaming {
            request.setValue("text/event-stream, application/json",forHTTPHeaderField:"Accept")
        }
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        return request
    }
}

