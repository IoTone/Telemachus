"""Read openapi.json on stdin and a TMACH_CHECK_RESPONSES file; print the operations whose
answer is described and was never checked. ELSEWHERE is what another suite drives."""
import json
import re
import sys

ELSEWHERE = {
    "GET /api/kg/entities/{id}",             # doc-pipeline-smoke.sh
    "GET /api/repo-obj/{id}/form-fields",    # doc-pipeline-smoke.sh
    "POST /api/repo-obj/{id}/presign",       # s3-smoke.sh, which has the endpoint on
}
doc = json.load(sys.stdin)
seen = {re.sub(r"/[:*](\w+)", r"/{\1}", line.strip()) for line in open(sys.argv[1])}
declared = {f"{m.upper()} {p}" for p, ms in doc["paths"].items() for m, op in ms.items() if "responses" in op}
print(", ".join(sorted(declared - seen - set(ELSEWHERE))))
