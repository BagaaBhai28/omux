import Foundation
import Network
import OmuxSessions

/// One login attempt, reachable only on this Mac. The browser never receives a session.
@MainActor
final class DesktopLoginPage {
    struct Submission: Decodable, Sendable {
        let email: String
        let code: String?
    }
    private let listener: NWListener
    private let path = "/signin/" + UUID().uuidString
    private let google: URL
    private var waiting: CheckedContinuation<URL, Error>?
    private var active = true
    private var busy = false
    private var address: String?
    private var connections = Set<ObjectIdentifier>()
    private let submit: (Submission) async -> Bool

    init(google: URL, submit: @escaping (Submission) async -> Bool) throws {
        let config = NWParameters.tcp
        config.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: config)
        self.google = google
        self.submit = submit
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, let waiting = self.waiting else { return }
                    switch state {
                    case .ready:
                        guard let port = self.listener.port else { self.stop(); return }
                        let host = "127.0.0.1:\(port.rawValue)"
                        self.address = host
                        self.waiting = nil
                        waiting.resume(returning: URL(string: "http://\(host)\(self.path)")!)
                    case .failed, .cancelled, .waiting: self.stop()
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] peer in
                Task { @MainActor in
                    guard let self, self.active, self.connections.count < 12 else { peer.cancel(); return }
                    let id = ObjectIdentifier(peer)
                    self.connections.insert(id)
                    peer.start(queue: .main)
                    self.read(peer, Data())
                    self.limitLifetime(peer)
                }
            }
            listener.start(queue: .main)
        }
    }

    private func limitLifetime(_ peer: NWConnection) {
        Task { [weak self, weak peer] in
            try? await Task.sleep(for: .seconds(30))
            if let peer {
                self?.connections.remove(ObjectIdentifier(peer))
                peer.cancel()
            }
        }
    }

    func stop() {
        active = false
        listener.cancel()
        waiting?.resume(throwing: BrowserAuthError.browserUnavailable)
        waiting = nil
    }

    private func discard(_ peer: NWConnection) {
        connections.remove(ObjectIdentifier(peer))
        peer.cancel()
    }

    private func read(_ peer: NWConnection, _ data: Data) {
        peer.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] chunk, _, ended, error in
            Task { @MainActor in
                guard let self else { peer.cancel(); return }
                guard self.active, error == nil, let chunk, !chunk.isEmpty,
                      data.count + chunk.count <= 16384 else { self.discard(peer); return }
                let buffer = data + chunk
                guard let split = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                    if ended { self.discard(peer) } else { self.read(peer, buffer) }
                    return
                }
                let lines = String(decoding: buffer[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                var headers: [String:String] = [:]
                for line in lines.dropFirst() {
                    let pair = line.split(separator: ":", maxSplits: 1)
                    guard pair.count == 2 else { self.discard(peer); return }
                    let name = pair[0].lowercased()
                    guard headers[name] == nil else { self.discard(peer); return }
                    headers[name] = pair[1].trimmingCharacters(in: .whitespaces)
                }
                guard let address = self.address, headers["host"] == address, headers["transfer-encoding"] == nil else {
                    self.reply(peer, "Denied", status: "403 Forbidden"); return
                }
                if lines.first == "GET \(self.path) HTTP/1.1" {
                    self.reply(peer, self.html, html: true)
                    return
                }
                guard lines.first == "POST \(self.path) HTTP/1.1", headers["origin"] == "http://" + address,
                      headers["content-type"] == "application/json",
                      let length = Int(headers["content-length"] ?? ""), (1...1024).contains(length) else {
                    self.reply(peer, "Denied", status: "403 Forbidden"); return
                }
                let body = buffer[split.upperBound...]
                if body.count < length && !ended { self.read(peer, buffer); return }
                guard body.count == length, !self.busy,
                      let form = try? JSONDecoder().decode(Submission.self, from: body),
                      form.email.contains("@"), form.email.count <= 254,
                      form.code.map({ (6...10).contains($0.count) && $0.utf8.allSatisfy { (48...57).contains($0) } }) ?? true
                else { self.reply(peer, "Retry", status: "400 Bad Request"); return }
                self.busy = true
                let ok = await self.submit(form)
                self.busy = false
                self.reply(peer, ok ? (form.code == nil ? "sent" : "done") : "retry")
            }
        }
    }

    private func reply(_ peer: NWConnection, _ body: String, html: Bool = false, status: String = "200 OK") {
        let nonce = UUID().uuidString
        let content = body.replacingOccurrences(of: "SCRIPT_NONCE", with: nonce)
        let headers = ["HTTP/1.1 " + status, "Connection: close", "Cache-Control: no-store",
                       "Content-Type: " + (html ? "text/html" : "text/plain") + "; charset=utf-8",
                       "Referrer-Policy: no-referrer", "X-Content-Type-Options: nosniff",
                       "Content-Security-Policy: default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; connect-src 'self'; style-src 'unsafe-inline'; script-src 'nonce-\(nonce)'",
                       "Content-Length: \(content.utf8.count)"]
        let response = headers.joined(separator: "\r\n") + "\r\n\r\n" + content
        connections.remove(ObjectIdentifier(peer))
        peer.send(content: Data(response.utf8), completion: .contentProcessed { _ in peer.cancel() })
    }

    private var html: String {
        let link = google.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
        return """
        <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Sign in to Omux with Omnix</title>
        <style>
        :root{color-scheme:light dark;--line:#838a983f;--hint:light-dark(#535967,#b5bcc9)}
        *{box-sizing:border-box}body{margin:0;display:grid;place-items:center;min-height:100dvh;font:15px/1.5 system-ui}
        main{width:min(360px,90vw);padding:36px 0}b{letter-spacing:-.6px;font-size:19px}
        h1{font-size:29px;letter-spacing:-1px;margin:24px 0 4px}p,small{color:var(--hint)}p{margin:0 0 24px}
        a{color:inherit}button,input,.google{font:inherit;border:1px solid var(--line);border-radius:10px;padding:12px;width:100%;display:block}
        button,.google{cursor:pointer;font-weight:550;text-align:center;text-decoration:none}
        button{margin:14px 0;background:CanvasText;color:Canvas}button:disabled{opacity:.6}
        input{margin:6px 0 14px;background:transparent}label,small{font-size:14px}
        .or{display:flex;align-items:center;gap:12px;color:var(--hint);margin:18px 0}
        .or:after,.or:before{content:'';height:1px;flex:1;background:var(--line)}
        #status{margin:12px 0;color:var(--hint)}[hidden]{display:none}
        </style>
        <main><b>Omnix</b><h1 id="title">Sign in to Omux</h1>
        <p id="intro">Use your Omnix account to continue on this Mac.</p>
        <section id="options">
        <a class="google" href="\(link)">Continue with Google</a>
        <div class="or">or</div>
        <form id="signin"><label>Email address<input type="email" required autocomplete="email" id="email" maxlength="254" placeholder="you@example.com"></label>
        <label id="verify" hidden>Verification code<input id="code" autocomplete="one-time-code" inputmode="numeric" pattern="[0-9]{6,10}"></label>
        <button id="next">Continue with email</button></form>
        <button hidden id="restart">Use another email or resend</button>
        <small>New to Omnix? <a href="https://www.omni-x.co.in/register" target="_blank" rel="noopener noreferrer">Create an account</a></small>
        </section><div role="status" id="status"></div></main>
        <script nonce="SCRIPT_NONCE">
        const el=id=>document.getElementById(id),email=el('email'),code=el('code'),next=el('next'),statusText=el('status');
        el('restart').onclick=()=>location.reload();
        el('signin').onsubmit=async event=>{
          event.preventDefault();if(next.disabled)return;
          const verifying=code.required;next.disabled=true;email.readOnly=true;statusText.textContent='Please wait…';
          try{
            const response=await fetch(location.pathname,{method:'POST',headers:{'Content-Type':'application/json'},
              body:JSON.stringify({email:email.value.trim(),code:verifying?code.value:null})});
            const result=await response.text();
            if(result==='done'){
              el('title').textContent='Signed in to Omux';el('options').hidden=true;
              el('intro').textContent='Return to Omux on your Mac. You can close this tab.';statusText.textContent='';
            }else if(result==='sent'){
              el('verify').hidden=false;el('restart').hidden=false;code.required=true;code.focus();
              next.textContent='Sign in to Omux';statusText.textContent='Check your email for the verification code.';
            }else{statusText.textContent='Check your email or code and try again.'}
          }catch{statusText.textContent='Session unavailable. Start sign-in again from Omux.'}
          finally{next.disabled=false;email.readOnly=code.required}
        };
        </script></html>
        """
    }
}
