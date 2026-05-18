# ============================================================
# main.tf — GCP HTTPS Load Balancer with Private VM
# ============================================================
#
#  Architecture (what gets built):
#
#   Internet
#     │  HTTPS :443  (SSL terminates here)
#     ▼
#  [Global HTTPS Load Balancer]  ← uses fullchain.pem + privkey.pem
#     │  HTTP :80  (internal only)
#     ▼
#  [Private VM — no public IP]
#     │
#     ├─ Nginx (reverse proxy on port 80)
#     │     │
#     │     └─▶ Python app (port 3000, localhost only)
#     │
#     └─ Cloud NAT  ←  lets VM reach internet (apt-get, pip, etc.)
#
# ============================================================

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}

# ============================================================
# 1. VPC Network + Private Subnet
# ============================================================

resource "google_compute_network" "vpc" {
  name                    = "${var.prefix}-vpc"
  auto_create_subnetworks = false
  description             = "VPC for HTTPS architecture"
}

resource "google_compute_subnetwork" "private_subnet" {
  name          = "${var.prefix}-private-subnet"
  ip_cidr_range = var.subnet_cidr
  region        = var.region
  network       = google_compute_network.vpc.id

  # Needed so the private VM can reach Google APIs (e.g. Cloud Logging)
  private_ip_google_access = true
}

# ============================================================
# 2. Cloud NAT  —  lets the private VM download packages
#    (VM has no public IP, so NAT provides outbound internet)
# ============================================================

resource "google_compute_router" "nat_router" {
  name    = "${var.prefix}-router"
  region  = var.region
  network = google_compute_network.vpc.id
}

resource "google_compute_router_nat" "cloud_nat" {
  name                               = "${var.prefix}-cloud-nat"
  router                             = google_compute_router.nat_router.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# ============================================================
# 3. Firewall Rules
# ============================================================

# Allow GCP Load Balancer health-check probes to reach the VM
resource "google_compute_firewall" "allow_health_check" {
  name    = "${var.prefix}-allow-health-check"
  network = google_compute_network.vpc.id

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }

  # These IP ranges are owned by GCP for LB health checks — required
  source_ranges = ["35.191.0.0/16", "130.211.0.0/22"]
  target_tags   = ["backend-vm"]
  description   = "Allow GCP LB health check probes to reach backend VM"
}

# Allow SSH into the private VM via IAP (Google's secure tunnel — no bastion needed)
resource "google_compute_firewall" "allow_iap_ssh" {
  name    = "${var.prefix}-allow-iap-ssh"
  network = google_compute_network.vpc.id

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = ["35.235.240.0/20"] # Google IAP IP range
  target_tags   = ["backend-vm"]
  description   = "SSH access via Identity-Aware Proxy (no public IP needed)"
}

# ============================================================
# 4. Service Account for the VM
#    (gives VM permission to write logs)
# ============================================================

resource "google_service_account" "vm_sa" {
  account_id   = "${var.prefix}-vm-sa"
  display_name = "Backend VM Service Account"
}

resource "google_project_iam_member" "vm_sa_log_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.vm_sa.email}"
}

# ============================================================
# 5. Backend VM (private — no public IP)
#    Startup script installs Nginx + Python app automatically
# ============================================================

resource "google_compute_instance" "backend_vm" {
  name         = "${var.prefix}-backend-vm"
  machine_type = var.machine_type
  zone         = var.zone
  tags         = ["backend-vm"] # used by firewall rules above

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 20   # GB
      type  = "pd-balanced"
    }
  }

  network_interface {
    network    = google_compute_network.vpc.id
    subnetwork = google_compute_subnetwork.private_subnet.id
    # No access_config = NO public IP (private VM, reached only via LB)
  }

  metadata = {
    startup-script = <<-EOT
      #!/bin/bash
      set -e
      exec > /var/log/startup-script.log 2>&1

      echo "=== Starting VM setup ==="
      apt-get update -y
      apt-get install -y nginx python3

      # ── Python backend app (port 3000, localhost only) ──────
      mkdir -p /opt/app
      cat > /opt/app/app.py << 'PYEOF'
${local.python_app}
PYEOF

      # ── systemd service to keep Python app running ───────────
      cat > /etc/systemd/system/pythonapp.service << 'SVCEOF'
${local.python_service}
SVCEOF

      systemctl daemon-reload
      systemctl enable pythonapp
      systemctl start pythonapp

      # ── Nginx reverse proxy (port 80 → localhost:3000) ───────
      cat > /etc/nginx/sites-available/default << 'NGINXEOF'
${local.nginx_config}
NGINXEOF

      nginx -t          # validate nginx config before restarting
      systemctl enable nginx
      systemctl restart nginx

      echo "=== VM setup complete ==="
    EOT
  }

  service_account {
    email  = google_service_account.vm_sa.email
    scopes = ["cloud-platform"]
  }

  # VM must wait for NAT to be ready before starting (needs internet for apt-get)
  depends_on = [google_compute_router_nat.cloud_nat]
}

# ============================================================
# 6. Instance Group  —  wraps the VM so the LB can target it
# ============================================================

resource "google_compute_instance_group" "backend_group" {
  name    = "${var.prefix}-backend-group"
  zone    = var.zone
  network = google_compute_network.vpc.id

  instances = [google_compute_instance.backend_vm.self_link]

  named_port {
    name = "http"
    port = 80
  }
}

# ============================================================
# 7. Health Check  —  LB probes /health every 5 seconds
# ============================================================

resource "google_compute_health_check" "http_health_check" {
  name                = "${var.prefix}-http-health-check"
  check_interval_sec  = 5
  timeout_sec         = 5
  healthy_threshold   = 2
  unhealthy_threshold = 3

  http_health_check {
    port         = 80
    request_path = "/health"
  }
}

# ============================================================
# 8. Backend Service  —  connects LB to instance group
# ============================================================

resource "google_compute_backend_service" "backend_service" {
  name                  = "${var.prefix}-backend-service"
  protocol              = "HTTP"
  port_name             = "http"
  timeout_sec           = 30
  load_balancing_scheme = "EXTERNAL"

  backend {
    group           = google_compute_instance_group.backend_group.self_link
    balancing_mode  = "UTILIZATION"
    capacity_scaler = 1.0
  }

  health_checks = [google_compute_health_check.http_health_check.id]

  log_config {
    enable      = true
    sample_rate = 1.0
  }
}

# ============================================================
# 9. URL Maps
#     HTTPS map  →  sends traffic to backend
#     HTTP map   →  redirects all HTTP to HTTPS
# ============================================================

# HTTPS traffic → backend VM
resource "google_compute_url_map" "https_url_map" {
  name            = "${var.prefix}-url-map"
  default_service = google_compute_backend_service.backend_service.id
}

# HTTP traffic → redirect to HTTPS (301)
resource "google_compute_url_map" "http_redirect" {
  name = "${var.prefix}-http-redirect"

  default_url_redirect {
    https_redirect         = true
    redirect_response_code = "MOVED_PERMANENTLY_DEFAULT"
    strip_query            = false
  }
}

# ============================================================
# 10. Target Proxies  —  entry points for the forwarding rules
# ============================================================

# HTTPS proxy — uses the SSL cert
resource "google_compute_target_https_proxy" "https_proxy" {
  name             = "${var.prefix}-https-proxy"
  url_map          = google_compute_url_map.https_url_map.id
  ssl_certificates = [google_compute_ssl_certificate.ssl.id]
}

# HTTP proxy — only used for the redirect to HTTPS
resource "google_compute_target_http_proxy" "http_proxy" {
  name    = "${var.prefix}-http-proxy"
  url_map = google_compute_url_map.http_redirect.id
}

# ============================================================
# 11. Static External IP for the Load Balancer
# ============================================================

resource "google_compute_global_address" "lb_ip" {
  name        = "${var.prefix}-lb-ip"
  description = "Static IP — point your DNS A record here after apply"
}

# ============================================================
# 12. Forwarding Rules  —  the internet entry points
#     port 443 → HTTPS proxy → backend
#     port 80  → HTTP proxy  → redirect to HTTPS
# ============================================================

resource "google_compute_global_forwarding_rule" "https" {
  name                  = "${var.prefix}-https-fwd"
  target                = google_compute_target_https_proxy.https_proxy.id
  port_range            = "443"
  ip_address            = google_compute_global_address.lb_ip.id
  load_balancing_scheme = "EXTERNAL"
}

resource "google_compute_global_forwarding_rule" "http" {
  name                  = "${var.prefix}-http-fwd"
  target                = google_compute_target_http_proxy.http_proxy.id
  port_range            = "80"
  ip_address            = google_compute_global_address.lb_ip.id
  load_balancing_scheme = "EXTERNAL"
}
