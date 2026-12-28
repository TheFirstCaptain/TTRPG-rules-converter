"""Build dashboard steps from durable review and export evidence."""


def phase_steps(state):
    tracker = state["tracker"]
    statuses = {}
    for line in tracker.splitlines():
        if line.startswith("|"):
            cells = [cell.strip() for cell in line.strip("|").split("|")]
            if len(cells) >= 2 and cells[1] in {"Done", "In progress", "Blocked", "Pending"}:
                statuses[cells[0]] = cells[1]

    total = state["total"]
    validated = state["validated"]
    run = state["appRun"]
    active = state["workerActive"]
    conversion_active = active and run.get("phase") == "conversion"
    vault_active = active and run.get("phase") == "vault"
    issues = state["contradictions"]
    resolved = sum(bool(item.get("ruling")) for item in issues)

    def step(title, status="Pending", done=None, count=None, detail=""):
        return dict(title=title, status=status, done=done, total=count, detail=detail)

    def coverage(title, count, key, is_active):
        status = statuses.get(key, "Pending")
        if validated or (total and count == total):
            status = "Done"
        elif status != "Blocked" and (count or is_active):
            status = "In progress"
        return step(title, status, count, total)

    final_status = statuses.get("Run final checks and resolve blockers", "Pending")
    all_reviewed = bool(total and state["reviewed"] == total and state["triaged"] == total)
    if validated:
        clarification = "Done"
    elif resolved < len(issues):
        clarification = "Blocked"
    elif final_status == "Blocked":
        clarification = "Blocked"
    elif all_reviewed and (issues or final_status == "Done"):
        clarification = "Done"
    else:
        clarification = "Pending"
    if validated:
        validation = "Done"
    elif final_status == "Blocked":
        validation = "Blocked"
    elif all_reviewed and conversion_active and clarification != "Blocked":
        validation = "In progress"
    else:
        validation = "Pending"

    conversion = [
        step("Identify source PDF", "Done" if validated or total else
             statuses.get("Identify the source PDF", "In progress" if conversion_active else "Pending")),
        coverage("Extract and triage pages", state["triaged"], "Extract text and triage pages", conversion_active),
        step("Reconstruct searchable Markdown", "Done" if validated or all_reviewed else
             statuses.get("Reconstruct the Markdown", "In progress" if conversion_active else "Pending")),
        coverage("Verify against PDF renders", state["reviewed"], "Verify against rendered pages", conversion_active),
        step("Resolve source contradictions", clarification, resolved, len(issues)),
        step("Independent validation", validation),
        step("Promote validated Markdown", "Done" if validated else "Pending"),
    ]

    export = state["export"]
    stage = export.get("step", "")
    phase_two = tracker.split("## Phase 2", 1)[-1] if "## Phase 2" in tracker else ""
    legacy_generated = "**Generated vault**" in phase_two
    generated = bool(validated and state["notes"] and
                     (stage.startswith("Vault generated") or legacy_generated or
                      statuses.get("Generate Obsidian vault") == "Done"))
    generating = vault_active and stage in {
        "Building notes and checking links", "Writing notes", "Preparing images", "Publishing vault"
    }
    selection_done = generated or generating or statuses.get("Review image candidates") == "Done"
    configured = generated or generating or statuses.get("Configure image crops") == "Done"
    application_status = statuses.get("Review in Obsidian", "Pending")
    if generated and "**Application review pending**" in phase_two and application_status == "Pending":
        application_status = "Blocked"

    def vault_status(name, fallback="Pending"):
        if not validated:
            return "Pending"
        recorded = statuses.get(name, "Pending")
        return fallback if recorded == "Pending" else recorded

    vault = [
        step("Confirm validated source", "Done" if validated else "Pending"),
        step("Review image candidates", vault_status("Review image candidates",
             "Done" if selection_done else "In progress" if vault_active else "Pending")),
        step("Configure image crops", vault_status("Configure image crops", "Done" if configured else "Pending")),
        step("Generate Obsidian vault", "In progress" if generating else vault_status("Generate Obsidian vault",
             "Done" if generated else
             "Blocked" if run.get("phase") == "vault" and run.get("status") == "error" else "Pending"),
             export.get("done") if generating else None,
             export.get("total") if generating else None, stage if generating else ""),
        step("Inspect crops and embeds", vault_status("Inspect crops and embeds")),
        step("Review in Obsidian", application_status if generated else "Pending"),
    ]
    return {"conversion": conversion, "vault": vault}
