#!/usr/bin/env python3
"""Generate Swift clients, compile them together and compare real HTTP exchanges."""

import argparse
import json
import shutil
import subprocess
import tempfile
import threading
from contextlib import nullcontext
from email import policy
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qsl, urlsplit

from cases import BINARY, BODY_TYPES, BYTES, FIELDS, FORM, JSON, MULTIPART, TEXT, matrix

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
ERROR_TYPE = "application/problem+json"
BATCH_SIZE = 16


def equal(label, actual, expected):
    if actual != expected:
        raise ValueError(f"{label}: expected {expected!r}, received {actual!r}")


def check_request(case, handler):
    equal("method", handler.command, case.method.upper())
    url = urlsplit(handler.path)
    equal("path", url.path, case.path)
    query = [("fixed", "a+b")]
    for key, value in case.query:
        query.extend((key, v) for v in (value if isinstance(value, list) else [value]))
    equal("query", parse_qsl(url.query, keep_blank_values=True, strict_parsing=True), query)

    media, schema = BODY_TYPES[case.body]
    raw = handler.rfile.read(int(handler.headers.get("Content-Length", "0")))
    if not media:
        equal("empty body", raw, b"")
        return
    equal("Content-Type count", len(handler.headers.get_all("Content-Type", [])), 1)
    equal("Content-Type", handler.headers.get_content_type(), media)
    if media == BINARY:
        equal("bytes", raw, BYTES)
    elif media == TEXT:
        equal("text", raw, case.value.encode())
    elif media == FORM:
        fields = parse_qsl(raw.decode(), keep_blank_values=True, strict_parsing=True)
        equal("form", fields, [("display_name", case.value)])
    elif media == MULTIPART:
        header = f'Content-Type: {handler.headers["Content-Type"]}\r\n\r\n'.encode()
        message = BytesParser(policy=policy.default).parsebytes(header + raw)
        equal("MIME defects", message.defects, [])
        parts = list(message.iter_parts())
        equal("parts", [p.get_param("name", header="Content-Disposition") for p in parts], ["file", "meta"])
        file, meta = parts
        equal("filename", file.get_filename(), "a.bin")
        equal("file type", file.get_content_type(), BINARY)
        equal("file bytes", file.get_payload(decode=True), BYTES)
        equal("metadata type", meta.get_content_type(), JSON)
        equal("metadata", json.loads(meta.get_payload(decode=True)), case.value)
    else:
        expected = {"display_name": case.value} if schema == FIELDS else case.value
        equal("JSON", json.loads(raw), expected)


def exchanges(cases):
    for case in cases:
        media, schema = case.reply
        if media == BINARY:
            body = BYTES
        elif media == TEXT:
            body = b"raw + text"
        else:
            body = json.dumps({"display_name": "reply"} if schema == FIELDS else "reply").encode()
        yield case, 200, media, body
        yield case, 204, None, b""
        yield case, 409, ERROR_TYPE, b'{"code":"bad_input","message":"Try again"}'
        yield case, 409, ERROR_TYPE, b'{"code":"other","message":"Unrecognized"}'
        yield case, 409, ERROR_TYPE, b'{"code":"bad_input","message":123}'


class Handler(BaseHTTPRequestHandler):
    timeout = 10

    def log_message(self, *args):
        pass

    def handle_request(self):
        server = self.server
        try:
            case, status, media, body = server.expected[server.index]
            check_request(case, self)
            server.index += 1
        except Exception as error:
            server.failure = error
            status, media, body = 500, TEXT, b"Contract mismatch"
        self.send_response(status)
        if media:
            self.send_header("Content-Type", media)
        if status != 204:
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = handle_request


def exercise(binary, cases, seed):
    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        server.expected = list(exchanges(cases))
        server.index = 0
        server.failure = None
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        url = f"http://127.0.0.1:{server.server_port}/v1?fixed=a%2Bb"
        try:
            result = subprocess.run([binary, url], timeout=180)
        except subprocess.TimeoutExpired as error:
            server.failure = error
        finally:
            server.shutdown()
            worker.join()
        if server.failure:
            reason = server.failure
            index = server.index
        elif result.returncode or server.index != len(server.expected):
            # A client-side decoding failure occurs after the exchange was sent.
            index = max(0, server.index - 1)
            reason = f"client exited {result.returncode} after {server.index} exchanges"
        else:
            print(f"Passed {len(cases)} contracts, {server.index} HTTP exchanges.", flush=True)
            return
        case = server.expected[min(index, len(server.expected) - 1)][0]
        raise SystemExit(f"{case.style} {case.method} {case.route} ({case.body}): {reason}\n"
                         f"Replay: python3 -B Tests/Contracts/run.py --seed {seed} --case {case.number}")


def build(package, product):
    command = ["swift", "build", "--product", product, "-j", "4"]
    if product == "Probe":
        command.extend(["-Xswiftc", "-strict-concurrency=complete", "-Xswiftc", "-warnings-as-errors"])
    subprocess.run(command, cwd=package, check=True)
    path = subprocess.check_output(["swift", "build", "--show-bin-path"], cwd=package, text=True).strip()
    return Path(path) / product


def generate(cli, stage, cases, seed):
    shutil.copy(HERE / "Package.swift", stage)
    sources = stage / "Sources"
    client = sources / "ContractClient"
    probe = sources / "Probe"
    client.mkdir(parents=True)
    probe.mkdir()
    shutil.copy(HERE / "Probe.swift", probe)
    functions = []
    # All documents share the same components. Compile the identical models
    # once and keep a distinct path namespace for each document.
    for start in range(0, len(cases), BATCH_SIZE):
        routes, calls = [], []
        for case in cases[start:start + BATCH_SIZE]:
            output = stage / "generated" / case.namespace
            spec = stage / f"{case.namespace}.json"
            spec.write_text(json.dumps(case.document()))
            options = [
                "module=ContractClient", "mergeSources=true",
                "generate=[paths,entities,enums]",
                "entities.protocols=[Codable,Equatable]",
                f"paths.namespace={case.namespace}", f"paths.style={case.style}",
                "paths.includeResponseHeaders=false", "paths.useDataForMultipartFormDataRequestBody=false",
                "paths.errorCodeProperty=code", "paths.errorMessageProperty=message",
            ]
            command = [cli, "generate", spec, "--output", output, "--strict"]
            for option in options:
                command.extend(["--config-option", option])
            try:
                subprocess.run(command, cwd=stage, stdout=subprocess.PIPE, text=True, timeout=30, check=True)
            except (subprocess.TimeoutExpired, subprocess.CalledProcessError) as error:
                raise SystemExit(f"Generation failed for case {case.number}\n{error.stdout}\n"
                                 f"Replay: python3 -B Tests/Contracts/run.py --seed {seed} --case {case.number}")
            if case is cases[0]:
                shutil.copy(output / "Entities.swift", client)
            else:
                equal(f"case {case.number} shared models", (output / "Entities.swift").read_bytes(),
                      (client / "Entities.swift").read_bytes())
            routes.append((output / "Paths.swift").read_text())
            calls.append("        " + case.swift())
        # Batching bounds the number of compiler inputs and the size of async functions.
        (client / f"Routes{start}.swift").write_text("\n".join(routes))
        functions.append(f"    func batch{start}() async throws {{\n" + "\n".join(calls) + "\n    }")
    dispatch = [f"        try await batch{i}()" for i in range(0, len(cases), BATCH_SIZE)]
    functions.append("    func runCases() async throws {\n" + "\n".join(dispatch) + "\n    }")
    imports = "import Foundation\nimport ContractClient\nimport TypedAPI\n"
    (probe / "Calls.swift").write_text(imports + "extension Probe {\n" + "\n".join(functions) + "\n}\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--case", type=int, help="run a single numbered contract")
    parser.add_argument("--keep", action="store_true", help="keep specs and Swift sources in the printed directory")
    args = parser.parse_args()
    cases = [c for c in matrix(args.seed) if args.case is None or args.case == c.number]
    if not cases:
        parser.error("unknown case number")
    print(f"Running {len(cases)} contracts with seed {args.seed}", flush=True)
    cli = build(ROOT, "create-api")
    scratch = ROOT / ".build"
    if args.keep:
        directory = tempfile.mkdtemp(dir=scratch, prefix="contracts-")
        print(f"Keeping generated package in {directory}", flush=True)
        workspace = nullcontext(directory)
    else:
        workspace = tempfile.TemporaryDirectory(dir=scratch, prefix="contracts-")
    with workspace as directory:
        stage = Path(directory)
        generate(cli, stage, cases, args.seed)
        try:
            binary = build(stage, "Probe")
        except subprocess.CalledProcessError:
            raise SystemExit(f"Build failed. Inspect the generated clients with --seed {args.seed} --keep")
        exercise(binary, cases, args.seed)


if __name__ == "__main__":
    main()
