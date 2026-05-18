# =============================================================
# locals.tf - Embedded app configs (startup script content)
# =============================================================

locals {

  # Python HTTP server (backend app on port 3000)
  python_app = <<-PYEOF
    from http.server import HTTPServer, BaseHTTPRequestHandler
    import json, socket, datetime

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            hostname = socket.gethostname()
            now      = datetime.datetime.utcnow().isoformat() + "Z"

            if self.path == "/health":
                body = json.dumps({"status": "healthy", "host": hostname}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
            else:
                body = f"""<!DOCTYPE html>
    <html>
    <head><title>GCP Private VM</title>
    <style>
      body {{ font-family: Arial, sans-serif; background: #f0f4f8; display: flex;
             justify-content: center; align-items: center; height: 100vh; margin: 0; }}
      .card {{ background: white; border-radius: 12px; padding: 40px 60px;
               box-shadow: 0 4px 20px rgba(0,0,0,.1); text-align: center; }}
      h1 {{ color: #1a73e8; }} p {{ color: #555; }}
      .badge {{ background: #34a853; color: white; border-radius: 20px;
                padding: 4px 14px; font-size: 13px; }}
    </style>
    </head>
    <body>
      <div class="card">
        <h1>Hello from Private GCP VM</h1>
        <p>Served securely via HTTPS Load Balancer → Nginx → Python</p>
        <p>Host: <strong>{hostname}</strong></p>
        <p>Time: <strong>{now}</strong></p>
        <p><span class="badge">✓ Private VM — No Public IP</span></p>
      </div>
    </body>
    </html>""".encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/html")

            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, format, *args):
            pass  # Suppress default access logs

    if __name__ == "__main__":
        server = HTTPServer(("127.0.0.1", 3000), Handler)
        print("Python app listening on 127.0.0.1:3000")
        server.serve_forever()
  PYEOF

  # systemd unit for the Python app
  python_service = <<-SVCEOF
    [Unit]
    Description=Python Backend Application
    After=network.target
    Wants=network.target

    [Service]
    Type=simple
    ExecStart=/usr/bin/python3 /opt/app/app.py
    Restart=always
    RestartSec=5
    StandardOutput=journal
    StandardError=journal
    User=www-data

    [Install]
    WantedBy=multi-user.target
  SVCEOF

  # Nginx reverse proxy configuration
  nginx_config = <<-NGINXEOF
    # GCP LB sends HTTP to the backend (SSL terminated at LB)
    server {
        listen 80 default_server;
        listen [::]:80 default_server;

        server_name _;

        # Health check endpoint for GCP LB probes
        location /health {
            proxy_pass         http://127.0.0.1:3000/health;
            proxy_http_version 1.1;
            proxy_set_header   Host $host;
            access_log         off;
        }

        # All other traffic proxied to Python backend
        location / {
            proxy_pass         http://127.0.0.1:3000;
            proxy_http_version 1.1;

            proxy_set_header   Host              $host;
            proxy_set_header   X-Real-IP         $remote_addr;
            proxy_set_header   X-Forwarded-For   $proxy_add_x_forwarded_for;
            proxy_set_header   X-Forwarded-Proto $scheme;

            proxy_connect_timeout 10s;
            proxy_read_timeout    30s;
        }

        # Block direct access to .env / hidden files
        location ~ /\. {
            deny all;
        }
    }
  NGINXEOF
}
