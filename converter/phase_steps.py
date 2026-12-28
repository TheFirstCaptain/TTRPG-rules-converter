"""Build dashboard steps from durable review and export evidence."""


from .tracker import tracker_rows, manifest_fingerprint


def phase_steps(state):
    tracker = state["tracker"]
    rows = tracker_rows(tracker)
    statuses = {name: status for name, (status, _) in rows.items()}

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
    fingerprint = state.get("manifestFingerprint")
    generated = bool(validated and state["notes"] and fingerprint and state.get("vaultPath"))
    generating = validated and (vault_active or state.get("exportActive")) and stage in {
        "Building notes and checking links", "Writing notes", "Preparing images", "Publishing vault"
    }
    selection_done = generated or generating or statuses.get("Review image candidates") == "Done"
    configured = generated or generating or statuses.get("Configure image crops") == "Done"
    application_status = statuses.get("Review in Obsidian", "Pending")
    approved = state.get("reviewFingerprint")
    review_matches = bool(fingerprint and approved == fingerprint)
    if application_status == "Done" and not review_matches:
        application_status = "Pending"
    if (legacy_generated and generated and not export.get("manifestFingerprint")
            and "**Application review pending**" in phase_two and application_status == "Pending"):
        application_status = "Blocked"

    inspection_status = statuses.get("Inspect crops and embeds", "Pending")
    inspection_fingerprint = manifest_fingerprint(rows.get("Inspect crops and embeds", ("", ""))[1])
    # Existing inspection evidence without a digest predates this feature. A current
    # matching final approval also confirms inspection of that particular export.
    legacy_inspection = not export.get("manifestFingerprint") and not approved and not inspection_fingerprint
    if inspection_status == "Done" and not (fingerprint and
            (inspection_fingerprint == fingerprint or review_matches or legacy_inspection)):
        inspection_status = "Pending"
    if not generated or generating:
        inspection_status = application_status = "Pending"

    def vault_status(name, fallback="Pending"):
        if not validated:
            return "Pending"
        recorded = statuses.get(name, "Pending")
        return fallback if recorded == "Pending" else recorded

    generation_status = "Pending"
    if generating:
        generation_status = "In progress"
    elif generated:
        generation_status = "Done"
    elif validated and (statuses.get("Generate Obsidian vault") in {"Done", "Blocked"}
                        or (run.get("phase") == "vault" and run.get("status") == "error")):
        generation_status = "Blocked"

    vault = [
        step("Confirm validated source", "Done" if validated else "Pending"),
        step("Review image candidates", vault_status("Review image candidates",
             "Done" if selection_done else "In progress" if vault_active else "Pending")),
        step("Configure image crops", vault_status("Configure image crops", "Done" if configured else "Pending")),
        step("Generate Obsidian vault", generation_status,
             export.get("done") if generating else None,
             export.get("total") if generating else None, stage if generating else ""),
        step("Inspect crops and embeds", inspection_status if validated else "Pending"),
        step("Review in Obsidian", application_status if generated else "Pending"),
    ]
    if vault[-1]["status"] == "Done" and any(entry["status"] != "Done" for entry in vault[:-1]):
        vault[-1]["status"] = "Pending"
    return {"conversion": conversion, "vault": vault}


def phase_statuses(state):
    """Aggregate the same steps used in the detail pane for sidebar indicators."""
    statuses = {}
    for phase, entries in state["steps"].items():
        if phase == "vault" and not state["validated"]:
            statuses[phase] = "Pending"
            continue
        values = [entry["status"] for entry in entries]
        run = state["appRun"]
        if values and all(value == "Done" for value in values):
            statuses[phase] = "Done"
        elif "Blocked" in values or (run.get("phase") == phase and run.get("status") == "error"):
            statuses[phase] = "Blocked"
        elif any(value in {"In progress", "Done"} for value in (values[1:] if phase == "vault" else values)):
            statuses[phase] = "In progress"
        else:
            statuses[phase] = "Pending"
    return statuses


def project_status(state):
    control = state["control"]
    if state["workerActive"] or state.get("exportActive"):
        return {"pause": "Pausing…", "stop": "Stopping…"}.get(control, "Running")
    if any(not item.get("ruling") for item in state["contradictions"]):
        return "Needs source clarification"
    if control in {"pause", "stop"}:
        return {"pause": "Paused", "stop": "Stopped"}[control]
    if state["appRun"].get("status") == "error":
        return "Needs attention"
    if state["validated"]:
        return "Validated"
    if not state["total"]:
        return "Ready to start"
    return f"{state['reviewed']}/{state['total']} reviewed · Ready to resume"
