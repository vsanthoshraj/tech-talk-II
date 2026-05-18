# =============================================================
# outputs.tf
# =============================================================

output "load_balancer_ip" {
  description = "Static IP of the HTTPS Load Balancer — point your DNS A record here"
  value       = google_compute_global_address.lb_ip.address
}

output "https_url" {
  description = "HTTPS URL (once DNS is configured)"
  value       = var.domain != "" ? "https://${var.domain}" : "https://<your-domain>"
}

output "backend_vm_name" {
  description = "Backend VM instance name"
  value       = google_compute_instance.backend_vm.name
}

output "backend_vm_internal_ip" {
  description = "Internal IP of the private VM"
  value       = google_compute_instance.backend_vm.network_interface[0].network_ip
}

output "ssh_command" {
  description = "SSH into the private VM via IAP (no public IP needed)"
  value       = "gcloud compute ssh ${google_compute_instance.backend_vm.name} --zone=${var.zone} --tunnel-through-iap"
}

output "dns_instruction" {
  description = "DNS record to create in Cloudflare / your DNS provider"
  value       = "Add an A record: @ → ${google_compute_global_address.lb_ip.address}"
}

output "health_check_name" {
  description = "Health check resource name"
  value       = google_compute_health_check.http_health_check.name
}

output "ssl_cert_name" {
  description = "SSL certificate resource name"
  value       = google_compute_ssl_certificate.ssl.name
}
