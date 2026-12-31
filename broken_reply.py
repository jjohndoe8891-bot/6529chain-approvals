import http.server
import subprocess
import sys
import threading

CASES = {
    "HTTP 503 (control)": (503, b"", 0),
    "connection closed without a reply": None,
    "reply cut short": (200, b'{"jsonrpc":', 500),
    "no result": (200, b'{"jsonrpc":"2.0","id":1}', 24),
    "null chain ID": (200, b'{"jsonrpc":"2.0","id":1,"result":null}', 38),
}

for name, reply in CASES.items():
    requests = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            self.rfile.read(int(self.headers["content-length"]))
            requests.append(1)
            if reply:
                status, body, length = reply
                self.send_response(status)
                self.send_header("content-length", str(length))
                self.end_headers()
                self.wfile.write(body)

        def log_message(self, *args):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_port}"
    done = subprocess.run([sys.executable, "tools/live_check.py", "--sepolia-rpc", url, "--mainnet-rpc", url],
                          capture_output=True, text=True)
    server.shutdown()
    print(f"{name}: exit {done.returncode}, requests: {len(requests)}\n  {done.stderr.strip().splitlines()[-1]}")
