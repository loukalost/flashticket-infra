variable "prefix" {
  description = "Préfixe des noms de ressources"
  type        = string
}

variable "visibility_timeout" {
  description = "Durée de visibilité de la file (s), au moins 6 x le timeout de process-order"
  type        = number
  default     = 60
}

variable "max_receive_count" {
  description = "Nombre de réceptions avant envoi en DLQ"
  type        = number
  default     = 3
}

variable "idempotency_ttl_attribute" {
  description = "Champ TTL de la table d'idempotence"
  type        = string
  default     = "ttl"
}

variable "stream_shard_count" {
  description = "Nombre de shards du flux Kinesis"
  type        = number
  default     = 1
}
