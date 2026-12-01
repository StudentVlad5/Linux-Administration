output "grafana_port_forward_cmd" {
  description = "Команда для прокидання порту Grafana"
  value       = "kubectl port-forward svc/grafana 3000:80 -n ${var.namespace}"
}

output "grafana_admin_user" {
  value = "admin"
}
