output "dc01_public_ip" {
  description = "RDP to this from your laptop"
  value       = azurerm_public_ip.dc01.ip_address
}

output "private_ips" {
  description = "RDP to these from inside DC01"
  value       = { for k, v in local.vms : k => v.ip }
}
