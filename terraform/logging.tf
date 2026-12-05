# LT-4: Enable network logging for security investigation
# Risk: 
# Reference: Microsoft Cloud Security Benchmark v2
resource "azurerm_monitor_diagnostic_setting" "aks_security" {
  name                           = "diag-${var.name_prefix}-aks-security"
  target_resource_id             = azurerm_kubernetes_cluster.aks.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.security.id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "kube-audit-admin"
  }
  enabled_log {
    category = "kube-apiserver"
  }
}

resource "azurerm_monitor_diagnostic_setting" "keyvault_security" {
  name                           = "diag-${var.name_prefix}-kv-security"
  target_resource_id             = azurerm_key_vault.kv.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.security.id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "AuditEvent"
  }
}

resource "azurerm_storage_account" "network_logs" {
  name                            = "st${var.name_prefix}logs${random_string.suffix.result}"
  resource_group_name             = azurerm_resource_group.rg.name
  location                        = azurerm_virtual_network.vnet.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
}

output "network_log_storage_id" {
  description = "Storage resource ID for the administrator-managed Network Watcher flow log."
  value       = azurerm_storage_account.network_logs.id
}

output "security_workspace_id" {
  description = "Existing security workspace ARM resource ID."
  value       = azurerm_log_analytics_workspace.security.id
}
