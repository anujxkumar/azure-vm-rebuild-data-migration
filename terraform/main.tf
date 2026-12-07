# Target VM for a rebuild migration: Windows Server, Trusted Launch, no public IP, data disk, domain join.

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {}
  subscription_id = var.subscription_id
}

variable "subscription_id" {
  type = string
}
variable "location" {
  type    = string
  default = "eastus"
}
variable "subnet_id" {
  type = string
}
variable "vm_name" {
  type    = string
  default = "vm-fs01"
}
variable "private_ip" {
  type    = string
  default = "10.1.2.10"
}
variable "admin_password" {
  type      = string
  sensitive = true
}
variable "data_disk_gb" {
  type    = number
  default = 512
}
variable "domain_name" {
  type    = string
  default = "ad.contoso.com"
}
variable "domain_ou" {
  type    = string
  default = "OU=Servers,DC=ad,DC=contoso,DC=com"
}
variable "domain_join_user" {
  type    = string
  default = "ad\\svc-domainjoin"
}
variable "domain_join_password" {
  type      = string
  sensitive = true
}

resource "azurerm_resource_group" "rg" {
  name     = "rg-rebuild-target"
  location = var.location
}

resource "azurerm_network_interface" "nic" {
  name                           = format("nic-%s", var.vm_name)
  location                       = azurerm_resource_group.rg.location
  resource_group_name            = azurerm_resource_group.rg.name
  accelerated_networking_enabled = true

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = var.subnet_id
    private_ip_address_allocation = "Static"
    private_ip_address            = var.private_ip
  }
}

resource "azurerm_windows_virtual_machine" "vm" {
  name                  = var.vm_name
  location              = azurerm_resource_group.rg.location
  resource_group_name   = azurerm_resource_group.rg.name
  size                  = "Standard_D4s_v5"
  zone                  = "1"
  admin_username        = "azadmin"
  admin_password        = var.admin_password
  network_interface_ids = [azurerm_network_interface.nic.id]
  secure_boot_enabled   = true
  vtpm_enabled          = true
  patch_mode            = "AutomaticByPlatform"

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Premium_LRS"
  }

  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = "2022-datacenter-azure-edition"
    version   = "latest"
  }

  boot_diagnostics {}
}

resource "azurerm_managed_disk" "data" {
  name                 = format("datadisk-%s-01", var.vm_name)
  location             = azurerm_resource_group.rg.location
  resource_group_name  = azurerm_resource_group.rg.name
  storage_account_type = "Premium_LRS"
  create_option        = "Empty"
  disk_size_gb         = var.data_disk_gb
  zone                 = "1"
}

resource "azurerm_virtual_machine_data_disk_attachment" "data" {
  managed_disk_id    = azurerm_managed_disk.data.id
  virtual_machine_id = azurerm_windows_virtual_machine.vm.id
  lun                = 0
  caching            = "None"
}

resource "azurerm_virtual_machine_extension" "domain_join" {
  name                 = "domain-join"
  virtual_machine_id   = azurerm_windows_virtual_machine.vm.id
  publisher            = "Microsoft.Compute"
  type                 = "JsonADDomainExtension"
  type_handler_version = "1.3"

  settings = jsonencode({
    Name    = var.domain_name
    OUPath  = var.domain_ou
    User    = var.domain_join_user
    Restart = "true"
    Options = "3"
  })

  protected_settings = jsonencode({
    Password = var.domain_join_password
  })
}
