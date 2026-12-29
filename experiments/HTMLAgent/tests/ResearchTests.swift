import Foundation
import WebKit

private final class WebFixture:URLProtocol,@unchecked Sendable {
    override class func canInit(with request:URLRequest)->Bool{true}
    override class func canonicalRequest(for request:URLRequest)->URLRequest{request}
    override func stopLoading(){}
    override func startLoading(){
        precondition(request.httpMethod=="GET" && request.httpBody==nil && request.value(forHTTPHeaderField:"Authorization")==nil
                     && request.value(forHTTPHeaderField:"Cookie")==nil && !request.httpShouldHandleCookies)
        let url=request.url!
        var type="text/html", text="<h1>Example article</h1>"
        if url.host=="www.bing.com" {
            precondition(url.path=="/search" && url.query?.contains("format=rss")==true && url.query?.contains("%2B")==true)
            type="text/xml"
            text="""
            <?xml version="1.0" encoding="utf-8"?><rss><channel>
            <item><title>有效结果</title><link>https://example.org/article</link><description><![CDATA[Search result]]></description></item>
            <item><title>内部</title><link>https://127.0.0.1/private</link></item>
            <item><title>重复</title><link>https://example.org/article</link></item>
            <item><title>有凭据</title><link>https://name:pass@example.com/</link></item>
            </channel></rss>
            """
        }
        if url.path=="/pdf" {type="application/pdf"}
        if url.path=="/moved" {
            let response=HTTPURLResponse(url:url,statusCode:301,httpVersion:"HTTP/1.1",
                                         headerFields:["Location":"https://example.org/final-article"])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if url.path=="/final-article" {
            text="<h1>Redirected article</h1>"
        }
        if url.path=="/redirect-private" {
            let response=HTTPURLResponse(url:url,statusCode:302,httpVersion:"HTTP/1.1",
                                         headerFields:["Location":"https://127.0.0.1/secret"])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if url.path.hasPrefix("/loop-") {
            let n = Int(url.path.dropFirst(6)) ?? 0
            let response=HTTPURLResponse(url:url,statusCode:302,httpVersion:"HTTP/1.1",
                                         headerFields:["Location":"https://example.org/loop-\(n+1)"])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if url.path=="/pkg.js" {
            type="application/javascript"
            text="window.DemoLib={ok:true};"
        }
        if url.path=="/demo/repo.zip" {
            type="application/zip"
            var bytes = Data([0x50, 0x4b, 0x03, 0x04])
            bytes.append(Data(repeating: 0, count: 32))
            let response=HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":type])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:bytes);client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response=HTTPURLResponse(url:url,statusCode:url.path=="/redirect" ? 302 : 200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":type])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(text.utf8));client?.urlProtocolDidFinishLoading(self)
    }
}

@main
struct ResearchTests {
    @MainActor static func main() async throws {
        for url in ["javascript:1","data:,abc","file:///etc/hosts","http://example.org","https://a.local","https://127.0.0.1/",
                    "https://100.64.0.2/","https://2130706433/","https://[::1]/","https://user:pw@example.org/path",
                    "https://localhost","https://a.b:8900","https://x.y.localhost","https://example.org:8050"] {
            precondition(ResearchLocation.publicURL(url)==nil,"应拒绝该地址")
        }
        let d=try ResearchLocation.destination("webkit.org")
        precondition(d.host=="webkit.org" && d.scheme=="https")
        let q=try ResearchLocation.destination("三角形 全等")
        precondition(q.host=="www.bing.com")
        let sandbox=ResearchReader(testProtocol:WebFixture.self)
        let response=try await sandbox.read(action:"search",value:"C++")
        let items=response["results"] as! [[String:String]]
        precondition(items.count==1 && items.first?["excerpt"]=="Search result")
        let article=try await sandbox.read(action:"read",value:items[0]["url"]!)
        precondition(article["body"] as? String == "<h1>Example article</h1>")
        let moved=try await sandbox.read(action:"read",value:"https://example.org/moved")
        precondition(moved["body"] as? String == "<h1>Redirected article</h1>" && moved["url"] as? String == "https://example.org/final-article")
        let pkg=try await sandbox.fetchPackage(urlString:"https://esm.sh/pkg.js")
        precondition((pkg["body"] as? String)?.contains("DemoLib") == true)
        let zip=try await sandbox.fetchArchive(urlString:"https://github.com/demo/repo.zip")
        precondition((zip["bytes"] as? Int ?? 0) >= 22)
        for text in ["https://example.org/pdf","https://example.org/redirect","https://example.org/redirect-private","https://example.org/loop-0","https://localhost/private"] {
            do {_=try await sandbox.read(action:"read",value:text);fatalError("应拒绝 \(text)")} catch {}
        }
        print("已验证 HTTPS、免认证隔离、搜索词转义、去重过滤、受控公网重定向、防 SSRF 跳转、包/归档下载与文件限制")
        if CommandLine.arguments.contains("--public-check") {
            let reader=ResearchReader()
            do {
                let result=try await reader.read(action:"search",value:"WebKit browser Apple")
                print("公开搜索结果数", (result["results"] as? [[String:String]])?.count ?? 0)
            } catch {print("公开搜索未成功",error.localizedDescription)}
            do {
                let doc=try await reader.read(action:"read",value:"https://webkit.org/")
                print("公开网页字符数", (doc["body"] as? String)?.count ?? 0)
            } catch {print("公开网页未成功",error.localizedDescription)}
        }
    }
}
