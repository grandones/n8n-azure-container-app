module "openai" {
  source  = "Azure/avm-res-cognitiveservices-account/azurerm"
  version = "0.7.0"

  location            = local.resource_group_location
  name                = module.naming.cognitive_account.name_unique
  resource_group_name = local.resource_group_name
  enable_telemetry    = var.enable_telemetry
  kind                = "OpenAI"
  # Existing subdomain; without it the module derives one from a random string.
  custom_subdomain_name = "azure-cognitive-jdaph"
  sku_name              = "S0"
  tags                  = var.tags

  cognitive_deployments = {
    "gpt-4.1" = {
      name = "gpt-4.1"
      model = {
        format  = "OpenAI"
        name    = "gpt-4.1"
        version = "2025-04-14"
      }
      scale = {
        type     = "GlobalStandard"
        capacity = 8
      }
    }
  }

}