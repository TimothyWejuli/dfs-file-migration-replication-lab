# One map drives all four VMs. Sizes and image SKUs come from variables.tf, so you can change them without editing this file.
locals {
  vms = {
    DC01 = {
      size      = var.server_size
      ip        = "10.0.1.4"
      public    = true
      publisher = "MicrosoftWindowsServer"
      offer     = "WindowsServer"
      sku       = var.server_image_sku
    }
    FS01 = {
      size      = var.server_size
      ip        = "10.0.1.5"
      public    = false
      publisher = "MicrosoftWindowsServer"
      offer     = "WindowsServer"
      sku       = var.server_image_sku
    }
    FS02 = {
      size      = var.server_size
      ip        = "10.0.1.6"
      public    = false
      publisher = "MicrosoftWindowsServer"
      offer     = "WindowsServer"
      sku       = var.server_image_sku
    }
    CLIENT01 = {
      size      = var.client_size
      ip        = "10.0.1.7"
      public    = false
      publisher = "MicrosoftWindowsDesktop"
      offer     = "windows-11"
      sku       = var.client_image_sku
    }
  }

  tags = {
    project = "dfs-migration-lab"
    owner   = "timothy"
  }
}

resource "azurerm_resource_group" "rg" {
  name     = "rg-dfs-lab"
  location = var.location
  tags     = local.tags
}

# DNS points at DC01 from the start, so every VM finds the domain once DC01 is promoted.
resource "azurerm_virtual_network" "vnet" {
  name                = "vnet-dfs"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  address_space       = ["10.0.0.0/16"]
  dns_servers         = ["10.0.1.4"]
  tags                = local.tags
}

resource "azurerm_subnet" "servers" {
  name                 = "snet-servers"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = ["10.0.1.0/24"]
}

# RDP allowed only from your IP. Traffic inside the subnet is allowed by Azure's default rules.
resource "azurerm_network_security_group" "nsg" {
  name                = "nsg-dfs"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  tags                = local.tags

  security_rule {
    name                       = "AllowRDPFromMe"
    priority                   = 1000
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "3389"
    source_address_prefix      = var.my_ip
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "servers" {
  subnet_id                 = azurerm_subnet.servers.id
  network_security_group_id = azurerm_network_security_group.nsg.id
}

# Only DC01 gets a public IP. It's the jump box for the other three VMs.
resource "azurerm_public_ip" "dc01" {
  name                = "pip-dc01"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}

resource "azurerm_network_interface" "nic" {
  for_each            = local.vms
  name                = "nic-${lower(each.key)}"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  tags                = local.tags

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = azurerm_subnet.servers.id
    private_ip_address_allocation = "Static"
    private_ip_address            = each.value.ip
    public_ip_address_id          = each.value.public ? azurerm_public_ip.dc01.id : null
  }
}

resource "azurerm_windows_virtual_machine" "vm" {
  for_each              = local.vms
  name                  = each.key
  computer_name         = each.key
  location              = azurerm_resource_group.rg.location
  resource_group_name   = azurerm_resource_group.rg.name
  size                  = each.value.size
  admin_username        = var.admin_username
  admin_password        = var.admin_password
  network_interface_ids = [azurerm_network_interface.nic[each.key].id]
  tags                  = local.tags

  # Standard SSD instead of the Premium default: the biggest cost saving, since disks bill even when VMs are off.
  os_disk {
    name                 = "osdisk-${lower(each.key)}"
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  source_image_reference {
    publisher = each.value.publisher
    offer     = each.value.offer
    sku       = each.value.sku
    version   = "latest"
  }
}

# Safety net: every VM shuts down at 10 PM Eastern.
resource "azurerm_dev_test_global_vm_shutdown_schedule" "nightly" {
  for_each              = local.vms
  virtual_machine_id    = azurerm_windows_virtual_machine.vm[each.key].id
  location              = azurerm_resource_group.rg.location
  enabled               = true
  daily_recurrence_time = "2200"
  timezone              = "Eastern Standard Time"

  notification_settings {
    enabled = false
  }
}
