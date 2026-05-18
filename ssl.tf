# ============================================================
# ssl.tf — SSL Certificate loaded from files in THIS folder
# ============================================================
#
# fullchain.pem  →  your SSL certificate chain (from Let's Encrypt)
# privkey.pem    →  your private key
#
# Both files are already in this folder — no action needed.
# Terraform reads them automatically using file().
#
# If you ever need to renew the certificate:
#   1. Replace fullchain.pem and privkey.pem in this folder
#   2. Run: terraform apply
#   Terraform will replace the GCP SSL cert with zero downtime.
# ============================================================

locals {
  # Read SSL files from the same folder as this .tf file
  ssl_certificate = file("${path.module}/fullchain.pem")
  ssl_private_key = file("${path.module}/privkey.pem")
}

resource "google_compute_ssl_certificate" "ssl" {
  name        = "${var.prefix}-ssl-cert"
  description = "SSL certificate from Let's Encrypt (loaded from local pem files)"
  certificate = local.ssl_certificate
  private_key = local.ssl_private_key

  lifecycle {
    create_before_destroy = true # zero-downtime cert rotation
  }
}
