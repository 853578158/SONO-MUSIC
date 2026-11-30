#!/usr/bin/env python3
"""Serve only the color workbench and its required handbook resources on loopback."""
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit

project = Path(__file__).resolve().parents[2]
allowed = [project / '设计规范/样例', project / 'Sono-Player-macOS/docs/design-system']
extensions = {'.html', '.js', '.css', '.png', '.jpg', '.jpeg', '.svg', '.webp', '.ico', '.woff', '.woff2'}

class WorkbenchHandler(SimpleHTTPRequestHandler):
    def translate_path(self, request_path):
        path = (project / unquote(urlsplit(request_path).path).lstrip('/')).resolve()
        if not any(path.is_relative_to(base) for base in allowed) or path.suffix.lower() not in extensions:
            return str(project / '.workbench-resource-not-served')
        return str(path)

    def list_directory(self, path):
        self.send_error(403, 'Directory listing is disabled')
        return None

    def end_headers(self):
        self.send_header('Cache-Control', 'no-store')
        super().end_headers()

if __name__ == '__main__':
    address = ('127.0.0.1', 8765)
    print('Color workbench: http://localhost:8765/设计规范/样例/index.html#matching', flush=True)
    ThreadingHTTPServer(address, WorkbenchHandler).serve_forever()
