# NS-6: Application Gateway WAF_v2 for ForgeTask.
# Terraform owns the Azure infrastructure and WAF policy; AGIC owns routing.
# Start in Detection. Change waf_mode in the committed configuration to
# Prevention after validation, not only in the Azure portal.

variable "waf_mode" {
  description = "WAF policy mode: Detection for initial testing, Prevention for normal operation."
  type        = string
  default     = "Prevention"
  validation {
    condition     = contains(["Detection", "Prevention"], var.waf_mode)
    error_message = "waf_mode must be Detection or Prevention."
  }
}

resource "azurerm_subnet" "appgw" {
  name                 = "snet-appgw"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = ["10.10.3.0/24"]
}

resource "azurerm_public_ip" "appgw" {
  name                = "pip-${var.name_prefix}-waf"
  location            = azurerm_virtual_network.vnet.location
  resource_group_name = azurerm_resource_group.rg.name
  allocation_method   = "Static"
  sku                 = "Standard"
  domain_name_label   = "${var.name_prefix}-waf-${random_string.suffix.result}"
}

resource "azurerm_web_application_firewall_policy" "appgw" {
  name                = "waf-${var.name_prefix}"
  location            = azurerm_virtual_network.vnet.location
  resource_group_name = azurerm_resource_group.rg.name

  policy_settings {
    enabled            = true
    mode               = var.waf_mode
    request_body_check = true
  }

  managed_rules {
    managed_rule_set {
      type    = "Microsoft_DefaultRuleSet"
      version = "2.2"
    }
  }

  # THIS IS NOT SUPPORTED BEACUSE OF "RateLimitRule" IN "Denmark East"
  # Initial lab threshold; tune using observed legitimate traffic.
  # Counts requests matching the login path prefix, grouped by source IP.
  #custom_rules {
  #  name                 = "RateLimitLogin"
  #  priority             = 100
  #  rule_type            = "RateLimitRule"
  #  rate_limit_duration  = "OneMin"
  #  rate_limit_threshold = 30
  #  group_rate_limit_by  = "ClientAddr"
  #  action               = "Block"
  #
  #  match_conditions {
  #    match_variables {
  #      variable_name = "RequestUri"
  #    }
  #    operator     = "BeginsWith"
  #    match_values = ["/api/auth/login"]
  #    transforms   = ["Lowercase"]
  #  }
  #}
}

resource "azurerm_application_gateway" "waf" {
  name                = "agw-${var.name_prefix}-waf"
  location            = azurerm_virtual_network.vnet.location
  resource_group_name = azurerm_resource_group.rg.name
  firewall_policy_id  = azurerm_web_application_firewall_policy.appgw.id

  sku {
    name = "WAF_v2"
    tier = "WAF_v2"
  }

  # Zero reserved minimum capacity units does NOT remove the fixed hourly fee.
  autoscale_configuration {
    min_capacity = 0
    max_capacity = 2
  }

  gateway_ip_configuration {
    name      = "appgw-subnet"
    subnet_id = azurerm_subnet.appgw.id
  }

  frontend_ip_configuration {
    name                 = "public-frontend"
    public_ip_address_id = azurerm_public_ip.appgw.id
  }

  ssl_policy {
    policy_type = "Predefined"
    policy_name = "AppGwSslPolicy20220101S"
  }

  # Empty bootstrap pool: no application traffic until AGIC reconciles Ingress.
  frontend_port {
    name = "bootstrap-http"
    port = 80
  }

  backend_address_pool {
    name = "bootstrap-empty"
  }

  backend_http_settings {
    name                  = "bootstrap-http"
    cookie_based_affinity = "Disabled"
    port                  = 80
    protocol              = "Http"
    request_timeout       = 30
  }

  http_listener {
    name                           = "bootstrap-listener"
    frontend_ip_configuration_name = "public-frontend"
    frontend_port_name             = "bootstrap-http"
    protocol                       = "Http"
  }

  request_routing_rule {
    name                       = "bootstrap-rule"
    priority                   = 100
    rule_type                  = "Basic"
    http_listener_name         = "bootstrap-listener"
    backend_address_pool_name  = "bootstrap-empty"
    backend_http_settings_name = "bootstrap-http"
  }

  # AGIC owns these routing and certificate collections after activation.
  # Do not ignore firewall_policy_id, sku, subnet or SSL policy.
  # Inspect a fresh plan after AGIC reconciles; do not apply unexpected drift.
  lifecycle {
    ignore_changes = [
      backend_address_pool,
      backend_http_settings,
      frontend_port,
      http_listener,
      probe,
      redirect_configuration,
      request_routing_rule,
      rewrite_rule_set,
      ssl_certificate,
      url_path_map,
      tags,
    ]
  }
}

# First part of LT-4/LT-5: reuse this workspace in the later logging control.
resource "azurerm_log_analytics_workspace" "security" {
  name                = "law-${var.name_prefix}-security-${random_string.suffix.result}"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

resource "azurerm_monitor_diagnostic_setting" "appgw" {
  name                           = "diag-${var.name_prefix}-waf"
  target_resource_id             = azurerm_application_gateway.waf.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.security.id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "ApplicationGatewayAccessLog"
  }

  enabled_log {
    category = "ApplicationGatewayFirewallLog"
  }
}

output "waf_fqdn" {
  description = "Public DNS hostname of Application Gateway."
  value       = azurerm_public_ip.appgw.fqdn
}

resource "azurerm_role_assignment" "agic_rg_reader" {
  scope                = azurerm_resource_group.rg.id
  role_definition_name = "Reader"
  principal_id         = azurerm_kubernetes_cluster.aks.ingress_application_gateway[0].ingress_application_gateway_identity[0].object_id
}

resource "azurerm_role_assignment" "agic_appgw_contributor" {
  scope                = azurerm_application_gateway.waf.id
  role_definition_name = "Contributor"
  principal_id         = azurerm_kubernetes_cluster.aks.ingress_application_gateway[0].ingress_application_gateway_identity[0].object_id
}

resource "azurerm_role_assignment" "agic_subnet_network_contributor" {
  scope                = azurerm_subnet.appgw.id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_kubernetes_cluster.aks.ingress_application_gateway[0].ingress_application_gateway_identity[0].object_id
}

