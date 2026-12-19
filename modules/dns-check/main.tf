# Попередження (не помилка) у звичайних plan/apply, якщо ім'я не веде на ingress LB.
# Усі DNS-запити тут у scoped data source, тож будь-яка помилка DNS теж лише попередження.
# Check дозволяє один data-блок, тому порівнюється лише ціль CNAME: для імен з A-записами
# це попередження хибне (повну перевірку A-записів робить scripts/bring-up.sh dns-check).
check "dns_points_to_ingress" {
  data "dns_cname_record_set" "host" {
    host = var.host
  }

  assert {
    condition     = lower(trimsuffix(data.dns_cname_record_set.host.cname, ".")) == lower(trimsuffix(var.ingress_hostname, "."))
    error_message = "${var.host} is a CNAME to '${data.dns_cname_record_set.host.cname}', not to the ingress load balancer ${var.ingress_hostname}. Point a CNAME at the load balancer (see docs/DEPLOYMENT.md, or run scripts/bring-up.sh dns-check)."
  }
}
