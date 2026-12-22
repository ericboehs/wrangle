#!/usr/bin/env python3
"""control.py LIST.json: can these tasks be passed on this guest at all?

Opens OSWorld's own right answer in the guest's LibreOffice, saves it, and scores that. A task whose right
answer fails after a mere save says nothing about an agent (some checkers compare shapes to the last unit,
which a save moves). WRANGLE_ATSPI_SSH is the command that reaches the guest. Exits 1 if any task fails."""
import base64, json, os, pathlib, shlex, subprocess, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
HOME = pathlib.Path(os.environ.get("WRANGLE_OSWORLD_HOME", pathlib.Path.home() / ".wrangle/osworld"))
EXAMPLES = HOME / "OSWorld/evaluation_examples/examples"
FORMATS = {".xlsx": "xlsx:Calc MS Excel 2007 XML", ".pptx": "pptx:Impress MS PowerPoint 2007 XML",
           ".docx": "docx:MS Word 2007 XML"}


def saved(path):
    """The file as the guest's LibreOffice writes it; None for a kind it is not asked to save."""
    kind = path.suffix.lower()
    if kind not in FORMATS:
        return None
    script = f"""d=$(mktemp -d); cd $d; base64 -d > in{kind} <<'DATA'
{base64.encodebytes(path.read_bytes()).decode()}DATA
mkdir out; timeout 60 soffice -env:UserInstallation=file://$d/profile --headless \\
  --convert-to {shlex.quote(FORMATS[kind])} --outdir out in{kind} >/dev/null 2>&1 </dev/null
cat out/in{kind}; rm -rf $d
"""
    ssh = shlex.split(os.environ["WRANGLE_ATSPI_SSH"])
    return subprocess.run([*ssh, "bash", "-s"], input=script.encode(), capture_output=True).stdout


def listed(value):
    return value if isinstance(value, list) else [value]


def main():
    grader = subprocess.Popen([sys.executable, HERE / "grade.py", "serve", HOME], text=True, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)

    def score(task, name, data):
        with tempfile.TemporaryDirectory() as folder:
            pathlib.Path(folder, name).write_bytes(data)
            grader.stdin.write(json.dumps({"task": task, "results": folder}) + "\n")
            grader.stdin.flush()
            return json.loads(grader.stdout.readline()).get("score", 0.0)

    failed = 0
    for task in json.load(open(sys.argv[1]))["tasks"]:
        evaluator = json.load(open(EXAMPLES / (task["osworld"] + ".json")))["evaluator"]
        scores = []
        for result, answer in zip(listed(evaluator["result"]), listed(evaluator.get("expected"))):
            if answer and answer["type"] == "cloud_file" and result["type"] == "vm_file":
                data = saved(HOME / "files" / answer["path"].split("/resolve/main/")[-1])
                if data is not None:
                    scores.append(score(task["osworld"], os.path.basename(result["path"]), data))
        verdict = "not checked" if not scores else "ok" if max(scores) == 1.0 else "CANNOT PASS"
        failed += verdict == "CANNOT PASS"
        print(f"{task['id']:32} {verdict}", flush=True)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
