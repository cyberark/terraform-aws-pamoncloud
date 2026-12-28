locals {
  # Network locals
  regions = {
    main_region = {
      name                       = "eu-west-1"
      pam_vpc_cidr               = "10.0.0.0/16"
      network_type               = "nat"
      users_access_cidr          = "192.168.0.0/16"
      administrative_access_cidr = "192.168.1.0/24"
    }
    dr_region = {
      name                       = "us-east-1"
      pam_vpc_cidr               = "10.1.0.0/16"
      network_type               = "nat"
      users_access_cidr          = "192.168.0.0/16"
      administrative_access_cidr = "192.168.3.0/24"
    }
  }
  # Sources allowed to send syslog to PTA (both VPCs by default). Add your SIEM or on-prem CIDRs here.
  pta_syslog_source_cidrs = [local.regions.main_region.pam_vpc_cidr, local.regions.dr_region.pam_vpc_cidr]

  # General locals
  common_tags = {
    Creator               = "CyberArk PAMonCloud via Terraform"
    Tf_Plan_Creation_Date = plantimestamp()
  }
  vault_admin_username = "Administrator"

  # Primary Vault locals
  vault_instance_name            = "[PAMonCloud_TF] Primary Vault"
  vault_instance_type            = "m5.2xlarge"
  vault_license_file             = "license.xml"
  vault_recovery_public_key_file = "recpub.key"
  vault_instance_hostname        = "vault"

  # DR Vault locals
  vaultdr_instance_name     = "[PAMonCloud_TF] Vault DR"
  vaultdr_instance_type     = "m5.2xlarge"
  vaultdr_instance_hostname = "vault-dr"

  # PVWA locals
  pvwa_instance_name     = "[PAMonCloud_TF] PVWA"
  pvwa_instance_type     = "m5.xlarge"
  pvwa_instance_hostname = "pvwa"

  # CPM locals
  cpm_instance_name     = "[PAMonCloud_TF] CPM"
  cpm_instance_type     = "m5.xlarge"
  cpm_instance_hostname = "cpm"

  # PSM locals
  psm_instance_name     = "[PAMonCloud_TF] PSM"
  psm_instance_type     = "m5.2xlarge"
  psm_instance_hostname = "psm"

  # PSMP locals
  psmp_instance_name     = "[PAMonCloud_TF] PSMP"
  psmp_instance_type     = "m5.xlarge"
  psmp_instance_hostname = "psmp"

  # PTA locals
  pta_instance_name     = "[PAMonCloud_TF] PTA"
  pta_instance_type     = "m5.xlarge"
  pta_instance_hostname = "pta"

  # Bastion locals (used when var.deploy_bastion is true; main region only)
  bastion_instance_name = "[PAMonCloud_TF] Bastion"
  bastion_instance_type = "m8i.large"
  bastion_aws_ami_owner = "amazon"
  bastion_aws_ami_filter_name = "Windows_Server-2022-English-Full-Base-*"
}

provider "aws" {
  region = local.regions.main_region.name
  alias  = "main"

  default_tags {
    tags = merge(
      local.common_tags,
      {
        Region_Role = "Primary"
      }
    )
  }
}

provider "aws" {
  region = local.regions.dr_region.name
  alias  = "dr"

  default_tags {
    tags = merge(
      local.common_tags,
      {
        Region_Role = "DR"
      }
    )
  }
}

################################################################################
# deploy_prerequisites Module
################################################################################
module "deploy_prep_main" {
  source = "../../modules/deploy_prerequisites"
  providers = {
    aws = aws.main
  }
}

module "deploy_prep_dr" {
  source = "../../modules/deploy_prerequisites"
  providers = {
    aws = aws.dr
  }
}

################################################################################
# pam_network Module
################################################################################
module "pam_network_main" {
  source = "../../modules/pam_network"
  providers = {
    aws = aws.main
  }
  pam_vpc_cidr               = local.regions.main_region.pam_vpc_cidr
  network_type               = local.regions.main_region.network_type
  users_access_cidr          = local.regions.main_region.users_access_cidr
  administrative_access_cidr = local.regions.main_region.administrative_access_cidr
  pta_syslog_source_cidrs    = local.pta_syslog_source_cidrs
  bastion_access_cidr        = var.bastion_access_cidr
}

module "pam_network_dr" {
  source = "../../modules/pam_network"
  providers = {
    aws = aws.dr
  }
  pam_vpc_cidr               = local.regions.dr_region.pam_vpc_cidr
  network_type               = local.regions.dr_region.network_type
  users_access_cidr          = local.regions.dr_region.users_access_cidr
  administrative_access_cidr = local.regions.dr_region.administrative_access_cidr
  pta_syslog_source_cidrs    = local.pta_syslog_source_cidrs
}

################################################################################
# bastion Module (optional; main region only)
################################################################################
module "bastion" {
  count  = var.deploy_bastion ? 1 : 0
  source = "../../modules/bastion"
  providers = {
    aws = aws.main
  }

  instance_name     = local.bastion_instance_name
  instance_type     = local.bastion_instance_type
  subnet_id               = module.pam_network_main.public_subnets[0]
  vpc_security_group_ids  = [module.pam_network_main.security_group_ids["Bastion"]]
  key_name                = var.key_name
  bastion_aws_ami_owner   = local.bastion_aws_ami_owner
  bastion_aws_ami_filter_name = local.bastion_aws_ami_filter_name

  depends_on = [module.pam_network_main]
}

################################################################################
# pam_network_peering Module
################################################################################
module "peering_connection_request" {
  source = "../../modules/pam_network_peering"
  providers = {
    aws = aws.main
  }
  action              = "request"
  vpc_id              = module.pam_network_main.vpc_id
  vpc_cidr            = local.regions.dr_region.pam_vpc_cidr
  request_peer_vpc_id = module.pam_network_dr.vpc_id
  request_peer_region = local.regions.dr_region.name
  subnet_cidr_map     = { for key, subnet in module.pam_network_dr.private_subnets_map : key => subnet.cidr_block }
  security_group_ids  = module.pam_network_main.security_group_ids
  sg_rules            = module.pam_network_main.sg_rules
  depends_on          = [module.pam_network_main, module.pam_network_dr]
}

module "peering_connection_accept" {
  source = "../../modules/pam_network_peering"
  providers = {
    aws = aws.dr
  }
  action             = "accept"
  accept_pcx_id      = module.peering_connection_request.peering_connection_id[0]
  vpc_id             = module.pam_network_dr.vpc_id
  vpc_cidr           = local.regions.main_region.pam_vpc_cidr
  subnet_cidr_map    = { for key, subnet in module.pam_network_main.private_subnets_map : key => subnet.cidr_block }
  security_group_ids = module.pam_network_dr.security_group_ids
  sg_rules           = module.pam_network_dr.sg_rules
  depends_on         = [module.peering_connection_request]
}

################################################################################
# vault Module
################################################################################
module "vault_instance" {
  source = "../../modules/vault"
  providers = {
    aws = aws.main
  }
  deployment_identifier          = module.deploy_prep_main.deployment_uid
  instance_name                  = local.vault_instance_name
  instance_type                  = local.vault_instance_type
  key_name                       = var.key_name
  subnet_id                      = module.pam_network_main.private_subnets_map["Vault Main Subnet"].id
  vpc_security_group_ids         = [module.pam_network_main.security_group_ids["Vault"]]
  ami_id                         = var.vault_ami_id
  vault_files_bucket             = var.vault_files_bucket
  license_file                   = local.vault_license_file
  recovery_public_key_file       = local.vault_recovery_public_key_file
  instance_hostname              = local.vault_instance_hostname
  vault_master_password          = var.vault_master_password
  vault_admin_password           = var.vault_admin_password
  vault_dr_password              = var.vault_dr_password
  vault_dr_secret                = var.vault_dr_secret
  log_group_name                 = module.deploy_prep_main.log_group_name
  manage_ssm_password_lambda     = module.deploy_prep_main.manage_ssm_password_lambda
  retrieve_success_signal_lambda = module.deploy_prep_main.retrieve_success_signal_lambda
  remove_permissions_lambda      = module.deploy_prep_main.remove_permissions_lambda
  depends_on                     = [module.deploy_prep_main, module.pam_network_main]
}

################################################################################
# vault_dr Module
################################################################################
module "vault_dr_instance" {
  source = "../../modules/vault_dr"
  providers = {
    aws = aws.dr
  }
  deployment_identifier          = module.deploy_prep_dr.deployment_uid
  instance_name                  = local.vaultdr_instance_name
  instance_type                  = local.vaultdr_instance_type
  key_name                       = var.key_name
  subnet_id                      = module.pam_network_dr.private_subnets_map["Vault DR Subnet"].id
  vpc_security_group_ids         = [module.pam_network_dr.security_group_ids["Vault"]]
  ami_id                         = var.vault_dr_ami_id
  primary_vault_ip               = module.vault_instance.instance_ip_address
  instance_hostname              = local.vaultdr_instance_hostname
  vault_dr_password              = var.vault_dr_password
  vault_dr_secret                = var.vault_dr_secret
  log_group_name                 = module.deploy_prep_dr.log_group_name
  manage_ssm_password_lambda     = module.deploy_prep_dr.manage_ssm_password_lambda
  retrieve_success_signal_lambda = module.deploy_prep_dr.retrieve_success_signal_lambda
  remove_permissions_lambda      = module.deploy_prep_dr.remove_permissions_lambda
  depends_on                     = [module.deploy_prep_dr, module.vault_instance, module.peering_connection_accept]
}

################################################################################
# component Module
################################################################################
module "pvwa_instance" {
  source = "../../modules/component"
  providers = {
    aws = aws.main
  }
  deployment_identifier          = module.deploy_prep_main.deployment_uid
  instance_name                  = local.pvwa_instance_name
  instance_type                  = local.pvwa_instance_type
  key_name                       = var.key_name
  subnet_id                      = module.pam_network_main.private_subnets_map["PVWA Main Subnet"].id
  vpc_security_group_ids         = [module.pam_network_main.security_group_ids["PVWA"]]
  ami_id                         = var.pvwa_ami_id
  primary_vault_ip               = module.vault_instance.instance_ip_address
  vault_dr_ip                    = module.vault_dr_instance.instance_ip_address
  instance_hostname              = local.pvwa_instance_hostname
  component                      = "PVWA"
  vault_admin_username           = local.vault_admin_username
  vault_admin_password           = var.vault_admin_password
  log_group_name                 = module.deploy_prep_main.log_group_name
  manage_ssm_password_lambda     = module.deploy_prep_main.manage_ssm_password_lambda
  retrieve_success_signal_lambda = module.deploy_prep_main.retrieve_success_signal_lambda
  depends_on                     = [module.vault_dr_instance]
}

module "cpm_instance" {
  source = "../../modules/component"
  providers = {
    aws = aws.main
  }
  deployment_identifier          = module.deploy_prep_main.deployment_uid
  instance_name                  = local.cpm_instance_name
  instance_type                  = local.cpm_instance_type
  key_name                       = var.key_name
  subnet_id                      = module.pam_network_main.private_subnets_map["CPM Main Subnet"].id
  vpc_security_group_ids         = [module.pam_network_main.security_group_ids["CPM"]]
  ami_id                         = var.cpm_ami_id
  primary_vault_ip               = module.vault_instance.instance_ip_address
  vault_dr_ip                    = module.vault_dr_instance.instance_ip_address
  pvwa_private_endpoint          = module.pvwa_instance.instance_ip_address
  instance_hostname              = local.cpm_instance_hostname
  component                      = "CPM"
  vault_admin_username           = local.vault_admin_username
  vault_admin_password           = var.vault_admin_password
  log_group_name                 = module.deploy_prep_main.log_group_name
  manage_ssm_password_lambda     = module.deploy_prep_main.manage_ssm_password_lambda
  retrieve_success_signal_lambda = module.deploy_prep_main.retrieve_success_signal_lambda
  depends_on                     = [module.pvwa_instance]
}

module "psm_instance" {
  source = "../../modules/component"
  providers = {
    aws = aws.main
  }
  deployment_identifier          = module.deploy_prep_main.deployment_uid
  instance_name                  = local.psm_instance_name
  instance_type                  = local.psm_instance_type
  key_name                       = var.key_name
  subnet_id                      = module.pam_network_main.private_subnets_map["PSM Main Subnet"].id
  vpc_security_group_ids         = [module.pam_network_main.security_group_ids["PSM"]]
  ami_id                         = var.psm_ami_id
  primary_vault_ip               = module.vault_instance.instance_ip_address
  vault_dr_ip                    = module.vault_dr_instance.instance_ip_address
  instance_hostname              = local.psm_instance_hostname
  component                      = "PSM"
  vault_admin_username           = local.vault_admin_username
  vault_admin_password           = var.vault_admin_password
  log_group_name                 = module.deploy_prep_main.log_group_name
  manage_ssm_password_lambda     = module.deploy_prep_main.manage_ssm_password_lambda
  retrieve_success_signal_lambda = module.deploy_prep_main.retrieve_success_signal_lambda
  depends_on                     = [module.cpm_instance]
}

module "psmp_instance" {
  source = "../../modules/component"
  providers = {
    aws = aws.main
  }
  deployment_identifier          = module.deploy_prep_main.deployment_uid
  instance_name                  = local.psmp_instance_name
  instance_type                  = local.psmp_instance_type
  key_name                       = var.key_name
  subnet_id                      = module.pam_network_main.private_subnets_map["PSMP Main Subnet"].id
  vpc_security_group_ids         = [module.pam_network_main.security_group_ids["PSMP"]]
  ami_id                         = var.psmp_ami_id
  primary_vault_ip               = module.vault_instance.instance_ip_address
  vault_dr_ip                    = module.vault_dr_instance.instance_ip_address
  instance_hostname              = local.psmp_instance_hostname
  component                      = "PSMP"
  vault_admin_username           = local.vault_admin_username
  vault_admin_password           = var.vault_admin_password
  log_group_name                 = module.deploy_prep_main.log_group_name
  manage_ssm_password_lambda     = module.deploy_prep_main.manage_ssm_password_lambda
  retrieve_success_signal_lambda = module.deploy_prep_main.retrieve_success_signal_lambda
  depends_on                     = [module.cpm_instance]
}

module "pta_instance" {
  source = "../../modules/component"
  providers = {
    aws = aws.main
  }
  deployment_identifier          = module.deploy_prep_main.deployment_uid
  instance_name                  = local.pta_instance_name
  instance_type                  = local.pta_instance_type
  key_name                       = var.key_name
  subnet_id                      = module.pam_network_main.private_subnets_map["PTA Main Subnet"].id
  vpc_security_group_ids         = [module.pam_network_main.security_group_ids["PTA"]]
  ami_id                         = var.pta_ami_id
  primary_vault_ip               = module.vault_instance.instance_ip_address
  vault_dr_ip                    = module.vault_dr_instance.instance_ip_address
  pvwa_private_endpoint          = module.pvwa_instance.instance_private_dns
  instance_hostname              = local.pta_instance_hostname
  component                      = "PTA"
  vault_admin_username           = local.vault_admin_username
  vault_admin_password           = var.vault_admin_password
  log_group_name                 = module.deploy_prep_main.log_group_name
  manage_ssm_password_lambda     = module.deploy_prep_main.manage_ssm_password_lambda
  retrieve_success_signal_lambda = module.deploy_prep_main.retrieve_success_signal_lambda
  depends_on                     = [module.psm_instance, module.psmp_instance]
}