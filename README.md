# GCP HTTPS Architecture — Terraform IaC

Deploys a secure HTTPS setup on GCP matching the architecture from the presentation:

```
Internet User
     │
  HTTPS (443)
     ▼
GCP HTTPS Load Balancer  ← Static IP  ← DNS A record
  (SSL Termination)
  Self-managed Let's Encrypt cert
     │
  HTTP (80)
     ▼
┌─────────────────────────────┐
│  Private Network            │
│  Private VM (no public IP)  │
│     │                       │
│  Nginx Reverse Proxy        │
│     │                       │
│  Python Backend App (:3000) │
└─────────────────────────────┘
     ▲
  Cloud NAT (outbound only)
```

## Resources Created

| Resource | Name | Purpose |
|---|---|---|
| VPC + Subnet | `{prefix}-vpc` | Private network |
| Cloud Router + NAT | `{prefix}-router` | Outbound internet for private VM |
| Compute Instance | `{prefix}-backend-vm` | Private VM, NO public IP |
| Unmanaged Instance Group | `{prefix}-backend-group` | LB backend target |
| HTTP Health Check | `{prefix}-http-health-check` | Verify VM on port 80 |
| Backend Service | `{prefix}-backend-service` | LB → Instance Group |
| SSL Certificate | `{prefix}-ssl-cert` | Self-managed (Let's Encrypt) |
| URL Map (HTTPS) | `{prefix}-url-map` | Route to backend |
| URL Map (HTTP) | `{prefix}-http-redirect` | Redirect HTTP → HTTPS |
| Target HTTPS Proxy | `{prefix}-https-proxy` | Terminates SSL |
| Target HTTP Proxy | `{prefix}-http-proxy` | Redirect only |
| Global Static IP | `{prefix}-lb-ip` | LB frontend IP |
| Forwarding Rule (443) | `{prefix}-https-forwarding-rule` | HTTPS entry |
| Forwarding Rule (80) | `{prefix}-http-forwarding-rule` | HTTP redirect |
| Firewall: Health Check | `{prefix}-allow-health-check` | 35.191.0.0/16, 130.211.0.0/22 → :80,443 |
| Firewall: IAP SSH | `{prefix}-allow-iap-ssh` | 35.235.240.0/20 → :22 |

---

## Prerequisites

1. **Terraform** ≥ 1.5  
   ```bash
   brew install terraform   # macOS
   # or: https://developer.hashicorp.com/terraform/downloads
   ```

2. **GCP CLI** authenticated  
   ```bash
   gcloud auth application-default login
   ```

3. **APIs enabled** in your GCP project  
   ```bash
   gcloud services enable compute.googleapis.com \
     iam.googleapis.com \
     cloudresourcemanager.googleapis.com
   ```

4. **A domain** with DNS managed (Cloudflare or any provider)

---

## Step 1 — Get Let's Encrypt Certificate

Run this on **any VM that has a public IP** (you can use Cloud Shell or a temp VM).  
Port 80 must be reachable for the ACME challenge.

```bash
sudo apt install certbot -y
sudo certbot certonly --standalone -d your-domain.com

# Files will be at:
sudo ls /etc/letsencrypt/live/your-domain.com/
# fullchain.pem  privkey.pem  cert.pem  chain.pem
```

---

## Step 2 — Configure Variables

```bash
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars`:
```hcl
project_id = "your-gcp-project-id"
domain     = "your-domain.com"

ssl_certificate = file("/etc/letsencrypt/live/your-domain.com/fullchain.pem")
ssl_private_key = file("/etc/letsencrypt/live/your-domain.com/privkey.pem")
```

Or use environment variables (more secure):
```bash
export TF_VAR_ssl_certificate=$(sudo cat /etc/letsencrypt/live/your-domain.com/fullchain.pem)
export TF_VAR_ssl_private_key=$(sudo cat /etc/letsencrypt/live/your-domain.com/privkey.pem)
```

---

## Step 3 — Deploy

```bash
terraform init
terraform plan
terraform apply
```

---

## Step 4 — Configure DNS

After `apply`, note the output:
```
load_balancer_ip = "34.xx.xx.xx"
dns_instruction  = "Add an A record: @ → 34.xx.xx.xx"
```

In **Cloudflare** (or your DNS provider):
- Type: `A`
- Name: `@` (or your subdomain)
- Value: `34.xx.xx.xx` (the LB IP)
- Proxy: **DNS only** (grey cloud) — required for SSL cert validation

---

## Step 5 — Verify

Wait ~2-5 minutes for the LB to become healthy, then:
```bash
curl https://your-domain.com
# → Hello from Private GCP VM
```

---

## SSH into Private VM (no public IP)

```bash
gcloud compute ssh sk-ssl-backend-vm \
  --zone=us-central1-a \
  --tunnel-through-iap
```

Check app logs:
```bash
sudo journalctl -u pythonapp -f
sudo journalctl -u nginx -f
sudo tail -f /var/log/startup-script.log
```

---

## SSL Certificate Renewal

Let's Encrypt certs expire every 90 days. To renew:

```bash
# 1. Renew on your certbot machine
sudo certbot renew

# 2. Update the Terraform SSL cert resource
# Edit terraform.tfvars with new cert contents, then:
terraform apply
```

> **Tip**: The `lifecycle { create_before_destroy = true }` block ensures zero-downtime cert rotation.

---

## Tear Down

```bash
terraform destroy
```

---

## File Structure

```
terraform-gcp-https/
├── main.tf                  # All GCP resources
├── locals.tf                # Python app + Nginx + systemd configs
├── variables.tf             # Input variables
├── outputs.tf               # Useful outputs
├── terraform.tfvars.example # Example values (copy → terraform.tfvars)
└── README.md                # This file
```

---

## Key Architecture Decisions

**Why unmanaged instance group?**  
A single private VM with no auto-scaling. Matches the presentation's setup exactly. Swap for a managed instance group + instance template for production scale.

**Why HTTP between LB and VM?**  
SSL terminates at the GCP Load Balancer. Internal traffic is HTTP on port 80 — acceptable since it's within GCP's private network. For end-to-end encryption, configure Nginx with a self-signed cert and use HTTPS as the backend protocol.

**Why Cloud NAT?**  
The VM has no public IP, so it can't reach the internet directly. Cloud NAT provides outbound-only internet access (for `apt install`, etc.) without exposing the VM inbound.
