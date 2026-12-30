from ..storage import write_bytes, write_json


def save_report(path, report):
    write_json(path, report)
    rows = ["# Core AI pipeline run", "",
            f"- Recipe: {report['recipe']}",
            f"- Status: {report['status']}",
            f"- Started: {report['started']}",
            f"- Verification: {report['verification']}",
            "- A completed pipeline is not a production-readiness certification.", "",
            "| Stage | Result | Prepare/hash seconds | Execute seconds | Origin |",
            "|---|---|---:|---:|---|"]
    for stage in report["stages"]:
        rows.append(f"| {stage['id']} | {stage['status']} | {stage.get('prepare_s', 0):.3f} | "
                    f"{stage.get('execute_s', 0):.3f} | {stage.get('origin', '')} |")
    if "error" in report:
        rows.extend(["", "Error:", "", "    " + report["error"].replace("\n", "\n    ")])
    write_bytes(path.with_suffix(".md"), ("\n".join(rows) + "\n").encode())
