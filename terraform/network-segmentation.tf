# NS-1: Filter inbound traffic to the private endpoint subnet.
# Risk: R-03 - Cloud misconfiguration and exposed services
# Reference: Microsoft Cloud Security Benchmark v2


resource "azurerm_network_security_group" "private_endpoints" {
  name                = "nsg-${var.name_prefix}-private-endpoints"
  location            = azurerm_virtual_network.vnet.location
  resource_group_name = azurerm_resource_group.rg.name

  security_rule {
    name                       = "Allow-AKS-PostgreSQL"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "5432"
    source_address_prefix      = azurerm_subnet.aks.address_prefixes[0]
    destination_address_prefix = azurerm_private_endpoint.postgres.private_service_connection[0].private_ip_address
  }

  security_rule {
    name                       = "Allow-AKS-KeyVault"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = azurerm_subnet.aks.address_prefixes[0]
    destination_address_prefix = azurerm_private_endpoint.keyvault.private_service_connection[0].private_ip_address
  }

  security_rule {
    name                       = "Deny-Other-Inbound"
    priority                   = 200
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = azurerm_subnet.private_endpoints.address_prefixes[0]
  }
}

resource "azurerm_subnet_network_security_group_association" "private_endpoints" {
  subnet_id                 = azurerm_subnet.private_endpoints.id
  network_security_group_id = azurerm_network_security_group.private_endpoints.id
}
