"""Scores a saved document with OSWorld's own checkers, away from OSWorld's VMs.

  grade.py fetch QUICK.json HOME   download the tasks' files and verify their checksums
  grade.py serve HOME              one JSON request per line on stdin, one JSON reply per line on stdout

A request is {"task": "libreoffice_calc/UUID", "results": DIR}; DIR holds the documents the run left,
by file name. The reply is {"score": 0..1} or {"error": "..."}.
"""
import contextlib
import hashlib
import json
import os
import pathlib
import sys
import types
import urllib.request


def local_path(home, url):
    return pathlib.Path(home) / "files" / url.split("/resolve/main/")[-1]


def fetch(manifest, home):
    for task in json.load(open(manifest))["tasks"]:
        for url, wanted in task["files"].items():
            path = local_path(home, url)
            if not path.exists():
                path.parent.mkdir(parents=True, exist_ok=True)
                urllib.request.urlretrieve(url, str(path) + ".part")
                os.rename(str(path) + ".part", path)
            found = hashlib.sha256(path.read_bytes()).hexdigest()
            if found != wanted:
                sys.exit("%s changed: %s, expected %s" % (path, found, wanted))
    print("ready in %s" % home)


def listed(value):
    return value if isinstance(value, list) else [value]


def score(metrics, home, task, results):
    """The part of OSWorld's DesktopEnv.evaluate these tasks use: files against files or rules."""
    evaluator = task["evaluator"]
    functions = listed(evaluator["func"])

    def argument(spec):
        kind = spec["type"]
        if kind == "vm_file" and not spec.get("multi"):
            path = pathlib.Path(results) / os.path.basename(spec["path"])
            return str(path) if path.exists() else None
        if kind == "cloud_file" and not spec.get("multi"):
            return str(local_path(home, spec["path"]))
        if kind == "rule":
            return spec["rules"]
        raise ValueError("unsupported evaluator input %r" % kind)

    def nth(key, index):
        value = evaluator.get(key)
        return value[index] if isinstance(evaluator["func"], list) and value else value

    scores = []
    for index, function in enumerate(functions):
        arguments = [argument(spec) for spec in (nth("result", index), nth("expected", index)) if spec]
        scores.append(float(getattr(metrics, function)(*arguments, **(nth("options", index) or {}))))
    return min(scores) if evaluator.get("conj", "and") == "and" else max(scores)


def serve(home):
    checkout = pathlib.Path(home) / "OSWorld"
    sys.path.insert(0, str(checkout))
    sys.modules["easyocr"] = types.ModuleType("easyocr")
    # The checkers print; only replies may reach stdout.
    with contextlib.redirect_stdout(sys.stderr):
        from desktop_env.evaluators import metrics
    for line in sys.stdin:
        request = json.loads(line)
        try:
            task = json.load(open(checkout / "evaluation_examples/examples" / (request["task"] + ".json")))
            with contextlib.redirect_stdout(sys.stderr):
                reply = {"score": score(metrics, home, task, request["results"])}
        except Exception as error:
            reply = {"error": "%s: %s" % (type(error).__name__, error)}
        print(json.dumps(reply), flush=True)


if __name__ == "__main__":
    {"fetch": fetch, "serve": serve}[sys.argv[1]](*sys.argv[2:])
