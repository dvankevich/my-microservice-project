#!/usr/bin/env python3
"""Об'єднує JSON-звіти DevSecOps-інструментів у єдиний HTML та Markdown звіт."""

from datetime import datetime, timezone
import html
import json
import os
import re

SEVERITY_ORDER = {
    "CRITICAL": 0,
    "HIGH": 1,
    "ERROR": 2,
    "MEDIUM": 3,
    "WARNING": 4,
    "LOW": 5,
    "INFO": 6,
    "INFORMATIONAL": 6,
}


def load_json(path):
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        return None
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def strip_html(text):
    clean = re.sub(r"<[^>]+>", " ", text or "")
    return re.sub(r"\s+", " ", clean).strip()


def sort_by_sev(items, key="severity"):
    return sorted(items, key=lambda x: SEVERITY_ORDER.get(str(x.get(key, "")).upper(), 99))


def parse_bandit(data):
    if data is None:
        return {"name": "Bandit (SAST Python AST)", "status": "SKIPPED", "summary": "Звіт відсутній", "findings": []}
    results = data.get("results", [])
    findings = []
    for item in results:
        findings.append({
            "severity": item.get("issue_severity", "UNKNOWN").upper(),
            "rule": f"{item.get('test_id', '')} ({item.get('test_name', '')})",
            "location": f"{item.get('filename', '')}:{item.get('line_number', '')}",
            "message": item.get("issue_text", ""),
            "confidence": item.get("issue_confidence", ""),
        })
    findings = sort_by_sev(findings)
    high_med = sum(1 for f in findings if f["severity"] in ("CRITICAL", "HIGH", "MEDIUM"))
    low = sum(1 for f in findings if f["severity"] == "LOW")
    status = "FAIL" if high_med > 0 else ("WARN" if low > 0 else "PASS")
    return {
        "name": "Bandit (SAST Python AST)",
        "status": status,
        "summary": f"CRITICAL/HIGH/MEDIUM: {high_med}, LOW: {low}",
        "findings": findings,
    }


def parse_semgrep(data):
    if data is None:
        return {"name": "Semgrep (SAST Django/Dockerfile)", "status": "SKIPPED", "summary": "Пропущено (швидкий режим dev)", "findings": []}
    results = data.get("results", [])
    findings = []
    for item in results:
        extra = item.get("extra", {})
        start = item.get("start", {})
        sev = extra.get("severity", "WARNING").upper()
        findings.append({
            "severity": sev,
            "rule": item.get("check_id", ""),
            "location": f"{item.get('path', '')}:{start.get('line', '')}",
            "message": extra.get("message", ""),
        })
    findings = sort_by_sev(findings)
    errors = sum(1 for f in findings if f["severity"] in ("ERROR", "CRITICAL", "HIGH"))
    status = "FAIL" if errors > 0 else ("WARN" if findings else "PASS")
    return {
        "name": "Semgrep (SAST Django/Dockerfile)",
        "status": status,
        "summary": f"ERROR/HIGH: {errors}, інші: {len(findings) - errors}",
        "findings": findings,
    }


def parse_gitleaks(data):
    if data is None:
        return {"name": "Gitleaks (Secret Scan)", "status": "SKIPPED", "summary": "Звіт відсутній", "findings": []}
    findings = []
    for item in data:
        commit = (item.get("Commit") or "")[:8]
        findings.append({
            "severity": "CRITICAL",
            "rule": item.get("RuleID", ""),
            "location": f"{item.get('File', '')}:{item.get('StartLine', '')} (commit {commit})",
            "message": item.get("Description", "Виявлено потенційний секрет"),
        })
    status = "FAIL" if findings else "PASS"
    return {
        "name": "Gitleaks (Secret Scan)",
        "status": status,
        "summary": f"Знайдено витоків: {len(findings)}",
        "findings": findings,
    }


def parse_trivy_iac(data):
    if data is None:
        return {"name": "Trivy Config (IaC: Terraform / Helm / Dockerfile)", "status": "SKIPPED", "summary": "Звіт відсутній", "findings": []}
    findings = []
    for res in data.get("Results") or []:
        target = res.get("Target", "")
        for mis in res.get("Misconfigurations") or []:
            cause = mis.get("CauseMetadata") or {}
            line = cause.get("StartLine")
            loc = f"{target}:{line}" if line else target
            findings.append({
                "severity": mis.get("Severity", "UNKNOWN").upper(),
                "rule": mis.get("AVDID") or mis.get("ID", ""),
                "location": loc,
                "message": mis.get("Title", ""),
                "url": mis.get("PrimaryURL", ""),
            })
    findings = sort_by_sev(findings)
    crit = sum(1 for f in findings if f["severity"] == "CRITICAL")
    high = sum(1 for f in findings if f["severity"] == "HIGH")
    other = len(findings) - crit - high
    status = "FAIL" if crit > 0 else ("WARN" if findings else "PASS")
    return {
        "name": "Trivy Config (IaC: Terraform / Helm / Dockerfile)",
        "status": status,
        "summary": f"CRITICAL: {crit}, HIGH: {high}, інші: {other}",
        "findings": findings,
    }


def parse_trivy_image(data):
    if data is None:
        return {"name": "Trivy Image (Container Vulnerabilities)", "status": "SKIPPED", "summary": "Пропущено (швидкий режим dev)", "findings": []}
    findings = []
    for res in data.get("Results") or []:
        target = res.get("Target", "")
        for vuln in res.get("Vulnerabilities") or []:
            pkg = vuln.get("PkgName", "")
            inst = vuln.get("InstalledVersion", "")
            fixed = vuln.get("FixedVersion", "немає патчу")
            findings.append({
                "severity": vuln.get("Severity", "UNKNOWN").upper(),
                "rule": vuln.get("VulnerabilityID", ""),
                "location": f"{pkg} ({inst} -> {fixed}) [{target}]",
                "message": vuln.get("Title") or vuln.get("Description", ""),
                "url": vuln.get("PrimaryURL", ""),
            })
    findings = sort_by_sev(findings)
    crit = sum(1 for f in findings if f["severity"] == "CRITICAL")
    high = sum(1 for f in findings if f["severity"] == "HIGH")
    status = "FAIL" if crit > 0 else ("WARN" if findings else "PASS")
    return {
        "name": "Trivy Image (Container Vulnerabilities)",
        "status": status,
        "summary": f"Виправні CRITICAL: {crit}, HIGH: {high}, інші: {len(findings) - crit - high}",
        "findings": findings,
    }


def parse_zap(data):
    if data is None:
        return {"name": "OWASP ZAP (DAST)", "status": "SKIPPED", "summary": "Не виконувався для цієї гілки/білду", "findings": []}
    risk_map = {"3": "HIGH", "2": "MEDIUM", "1": "LOW", "0": "INFO"}
    findings = []
    for site in data.get("site") or []:
        for alert in site.get("alerts") or []:
            sev = risk_map.get(str(alert.get("riskcode", "0")), "INFO")
            instances = alert.get("instances") or []
            sample_uri = instances[0].get("uri", "") if instances else site.get("@name", "")
            count = alert.get("count", len(instances))
            findings.append({
                "severity": sev,
                "rule": f"[{alert.get('pluginid', '')}] {alert.get('alert', '')}",
                "location": f"{sample_uri} (x{count})",
                "message": strip_html(alert.get("desc", ""))[:220],
            })
    findings = sort_by_sev(findings)
    high = sum(1 for f in findings if f["severity"] == "HIGH")
    med = sum(1 for f in findings if f["severity"] == "MEDIUM")
    low = sum(1 for f in findings if f["severity"] == "LOW")
    status = "FAIL" if high > 0 else ("WARN" if (med + low) > 0 else "PASS")
    return {
        "name": "OWASP ZAP (DAST)",
        "status": status,
        "summary": f"HIGH: {high}, MEDIUM: {med}, LOW: {low}",
        "findings": findings,
    }


def build_markdown(meta, sections):
    lines = [
        "# Зведений звіт безпеки (DevSecOps Pipeline)",
        "",
        f"- **Дата (UTC):** {meta['timestamp']}",
        f"- **Гілка / Білд:** `{meta['branch']}` / `#{meta['build']}`",
        f"- **Образ:** `{meta['image']}`",
        "",
        "## Загальний статус перевірок",
        "",
        "| Інструмент | Статус | Підсумок |",
        "| :--- | :---: | :--- |",
    ]
    for sec in sections:
        lines.append(f"| {sec['name']} | **{sec['status']}** | {sec['summary']} |")

    lines.append("")
    for sec in sections:
        lines.append(f"## {sec['name']} — {sec['status']}")
        lines.append("")
        if not sec["findings"]:
            lines.append(f"_{sec['summary']}. Знахідок немає._")
            lines.append("")
            continue

        lines.append("| Рівень | Правило / CVE | Розташування | Опис |")
        lines.append("| :--- | :--- | :--- | :--- |")
        for f in sec["findings"]:
            msg = f["message"].replace("|", "\\|").replace("\n", " ")
            loc = f["location"].replace("|", "\\|")
            rule = f["rule"].replace("|", "\\|")
            lines.append(f"| **{f['severity']}** | `{rule}` | `{loc}` | {msg} |")
        lines.append("")

    return "\n".join(lines)


def build_html(meta, sections):
    badge_colors = {
        "PASS": "#16a34a",
        "WARN": "#d97706",
        "FAIL": "#dc2626",
        "SKIPPED": "#64748b",
        "CRITICAL": "#991b1b",
        "HIGH": "#dc2626",
        "ERROR": "#dc2626",
        "MEDIUM": "#d97706",
        "WARNING": "#d97706",
        "LOW": "#2563eb",
        "INFO": "#475569",
    }

    def badge(label):
        color = badge_colors.get(label.upper(), "#475569")
        return f'<span class="badge" style="background:{color}">{html.escape(label)}</span>'

    summary_rows = []
    for sec in sections:
        summary_rows.append(
            f"<tr><td>{html.escape(sec['name'])}</td>"
            f"<td>{badge(sec['status'])}</td>"
            f"<td>{html.escape(sec['summary'])}</td></tr>"
        )

    detail_blocks = []
    for sec in sections:
        if not sec["findings"]:
            body = f'<p class="empty">{html.escape(sec["summary"])}. Знахідок немає.</p>'
        else:
            rows = []
            for f in sec["findings"]:
                url = f.get("url", "")
                rule_html = (
                    f'<a href="{html.escape(url)}" target="_blank">{html.escape(f["rule"])}</a>'
                    if url
                    else html.escape(f["rule"])
                )
                rows.append(
                    f"<tr>"
                    f"<td>{badge(f['severity'])}</td>"
                    f"<td><code>{rule_html}</code></td>"
                    f"<td><code>{html.escape(f['location'])}</code></td>"
                    f"<td>{html.escape(f['message'])}</td>"
                    f"</tr>"
                )
            body = (
                "<table><thead><tr><th>Рівень</th><th>Правило / CVE</th>"
                "<th>Розташування</th><th>Опис</th></tr></thead>"
                f"<tbody>{''.join(rows)}</tbody></table>"
            )
        detail_blocks.append(
            f"<section><h2>{html.escape(sec['name'])} {badge(sec['status'])}</h2>{body}</section>"
        )

    return f"""<!DOCTYPE html>
<html lang="uk">
<head>
<meta charset="utf-8">
<title>DevSecOps Security Report — Build #{html.escape(meta['build'])}</title>
<style>
  body {{ font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #f8fafc; color: #0f172a; margin: 0; padding: 24px; }}
  .container {{ max-width: 1200px; margin: 0 auto; }}
  header {{ background: #0f172a; color: #f8fafc; padding: 20px 24px; border-radius: 10px; margin-bottom: 24px; }}
  header h1 {{ margin: 0 0 8px 0; font-size: 22px; }}
  .meta {{ font-size: 13px; color: #cbd5e1; display: flex; gap: 24px; flex-wrap: wrap; }}
  section {{ background: #ffffff; border: 1px solid #e2e8f0; border-radius: 10px; padding: 18px 22px; margin-bottom: 20px; box-shadow: 0 1px 2px rgba(0,0,0,0.03); }}
  h2 {{ margin: 0 0 14px 0; font-size: 17px; display: flex; align-items: center; gap: 10px; }}
  table {{ width: 100%; border-collapse: collapse; font-size: 13px; }}
  th, td {{ text-align: left; padding: 10px 12px; border-bottom: 1px solid #e2e8f0; vertical-align: top; }}
  th {{ background: #f1f5f9; font-weight: 600; color: #334155; }}
  code {{ font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; background: #f1f5f9; padding: 2px 5px; border-radius: 4px; word-break: break-all; }}
  .badge {{ display: inline-block; color: #fff; font-weight: 600; font-size: 11px; padding: 2px 8px; border-radius: 999px; letter-spacing: 0.3px; }}
  .empty {{ color: #64748b; font-size: 14px; margin: 4px 0 0 0; }}
  a {{ color: #2563eb; text-decoration: none; }}
  a:hover {{ text-decoration: underline; }}
</style>
</head>
<body>
<div class="container">
  <header>
    <h1>Зведений звіт безпеки (DevSecOps Pipeline)</h1>
    <div class="meta">
      <span><strong>Дата (UTC):</strong> {html.escape(meta['timestamp'])}</span>
      <span><strong>Гілка:</strong> {html.escape(meta['branch'])}</span>
      <span><strong>Білд:</strong> #{html.escape(meta['build'])}</span>
      <span><strong>Образ:</strong> {html.escape(meta['image'])}</span>
    </div>
  </header>
  <section>
    <h2>Загальний статус перевірок</h2>
    <table>
      <thead><tr><th>Інструмент</th><th>Статус</th><th>Підсумок</th></tr></thead>
      <tbody>{''.join(summary_rows)}</tbody>
    </table>
  </section>
  {''.join(detail_blocks)}
</div>
</body>
</html>
"""


def main():
    ecr_repo = os.getenv("ECR_REPO_URL", "local")
    image_tag = os.getenv("IMAGE_TAG", "local")
    meta = {
        "timestamp": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S"),
        "branch": os.getenv("TRACKED_BRANCH", "local"),
        "build": os.getenv("BUILD_NUMBER", "manual"),
        "image": f"{ecr_repo}:{image_tag}" if ecr_repo != "local" else "local",
    }

    sections = [
        parse_bandit(load_json("bandit-report.json")),
        parse_semgrep(load_json("semgrep-report.json")),
        parse_gitleaks(load_json("gitleaks-report.json")),
        parse_trivy_iac(load_json("trivy-iac-report.json")),
        parse_trivy_image(load_json("trivy-image-report.json")),
        parse_zap(load_json("zap-report.json")),
    ]

    md_content = build_markdown(meta, sections)
    html_content = build_html(meta, sections)

    with open("security-report.md", "w", encoding="utf-8") as f:
        f.write(md_content)
    with open("security-report.html", "w", encoding="utf-8") as f:
        f.write(html_content)

    print(md_content)


if __name__ == "__main__":
    main()
