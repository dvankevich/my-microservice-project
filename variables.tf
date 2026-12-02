variable "db_password" {
  description = "Master password for AWS RDS / Aurora PostgreSQL"
  type        = string
  sensitive   = true
  default     = null
}

variable "domain" {
  description = "Базовий публічний домен. Імена сервісів збираються як <prefix>.<domain>."
  type        = string
  default     = "dvankevich.pp.ua"
}

variable "host_prefixes" {
  description = "Ліва частина імені для кожного сервісу й оточення."
  type = object({
    django         = string
    django_dev     = string
    django_staging = string
    jenkins        = string
    argocd         = string
    grafana        = string
    prometheus     = string
  })
  default = {
    django         = "django-app"
    django_dev     = "django-app-dev"
    django_staging = "django-app-staging"
    jenkins        = "jenkins"
    argocd         = "argocd"
    grafana        = "grafana"
    prometheus     = "prometheus"
  }
}

variable "acme_account" {
  description = "Локальна частина email Let's Encrypt. Адреса: <acme_account>@<domain>."
  type        = string
  default     = "admin"
}
