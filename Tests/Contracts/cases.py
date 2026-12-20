"""Small OpenAPI 3.1 documents and the corresponding Swift call sites."""

import itertools
import json
import random
from dataclasses import dataclass
from urllib.parse import quote

TEXT = "text/plain"
JSON = "application/json"
VENDOR = "application/vnd.example+json"
FORM = "application/x-www-form-urlencoded"
BINARY = "application/octet-stream"
MULTIPART = "multipart/form-data"
STRING = {"type": "string"}
FILE = {"type": "string", "format": "binary"}
FIELDS = {"$ref": "#/components/schemas/Fields"}
BODY_TYPES = {
    "none": (None, None),
    "text": (TEXT, STRING),
    "string": (JSON, STRING),
    "object": (JSON, FIELDS),
    "vendor": (VENDOR, FIELDS),
    "form": (FORM, FIELDS),
    "bytes": (BINARY, FILE),
    "upload": (MULTIPART, {
        "type": "object", "required": ["file", "meta"],
        "properties": {"file": FILE, "meta": STRING},
    }),
}
REPLIES = [(JSON, FIELDS), (TEXT, STRING), (BINARY, FILE), (JSON, STRING)]
BYTES = bytes([0, 255, 13, 10, 42])


def object_schema(**properties):
    return {"type": "object", "required": list(properties), "properties": properties}


SCHEMAS = {
    "Fields": object_schema(display_name=STRING),
    "Problem": object_schema(code={"type": "string", "enum": ["bad_input"]}, message=STRING),
}


def content(media, schema):
    return {"content": {media: {"schema": schema}}}


def literal(text):
    # The corpus contains only printable characters and escapes shared with Swift.
    return json.dumps(text, ensure_ascii=False)


@dataclass
class Case:
    number: int
    style: str
    method: str
    body: str
    route: str
    values: dict
    query: list
    value: str
    reply: tuple
    reverse: bool

    @property
    def namespace(self):
        return f"Contract{self.number:03}"

    @property
    def path(self):
        path = "/v1" + self.route
        for key, value in self.values.items():
            path = path.replace("{" + key + "}", quote(str(value), safe=""))
        return path

    def document(self):
        params = []
        for key, value in self.values.items():
            schema = STRING if isinstance(value, str) else {"type": "integer"}
            params.append({"in": "path", "name": key, "required": True, "schema": schema})
        for key, value in self.query:
            schema = {"type": "array", "items": STRING} if isinstance(value, list) else STRING
            params.append({"in": "query", "name": key, "required": True, "schema": schema})
        responses = {
            "200": {"description": "OK", **content(*self.reply)},
            "204": {"description": "Empty"},
            "409": {"description": "Conflict", **content(
                "application/problem+json", {"$ref": "#/components/schemas/Problem"})},
            "4XX": {"description": "Other client error"},
            "default": {"description": "Fallback"},
        }
        if self.reverse:
            responses = dict(reversed(list(responses.items())))
        operation = {"operationId": "submit", "parameters": params, "responses": responses}
        media, schema = BODY_TYPES[self.body]
        if media:
            body = {"required": True, **content(media, schema)}
            if media == MULTIPART:
                body["content"][media]["encoding"] = {"meta": {"contentType": JSON}}
            operation["requestBody"] = body
        return {
            "openapi": "3.1.0", "info": {"title": self.namespace, "version": "1"},
            "paths": {self.route: {self.method: operation}},
            "components": {"schemas": SCHEMAS},
        }

    def swift(self):
        args = []
        if self.style == "operations":
            endpoint = "submit"
            args.extend(f"{k}: {literal(v)}" for k, v in self.values.items())
        else:
            v = [literal(value) for value in self.values.values()]
            if self.route == "/files/{path}":
                endpoint = f"files.path({v[0]})"
            elif self.route == "/compare/{base}...{head}":
                endpoint = f"compare.base({v[0]}, head: {v[1]})"
            elif self.route == "/items/{id}":
                endpoint = f"items.id({v[0]})"
            else:
                endpoint = f"albums.slug({v[0]}).photos"
            endpoint += "." + self.method
        for key, value in self.query:
            label = "pathQuery" if key == "path" and self.style == "operations" else key
            args.append(f"{label}: {literal(value)}")
        text = literal(self.value)
        data = f"Data({list(BYTES)})"
        if self.body == "upload":
            args.extend([f'file: MultipartFile(data: {data}, fileName: "a.bin", mimeType: "{BINARY}")',
                         f"meta: {text}"])
        elif self.body in ("object", "vendor", "form"):
            args.append(f"Fields(displayName: {text})")
        elif self.body != "none":
            args.append(data if self.body == "bytes" else text)
        expected = {JSON: '"reply"', TEXT: '"raw + text"', BINARY: data}[self.reply[0]]
        if self.reply[1] == FIELDS:
            expected = 'Fields(displayName: "reply")'
        call = f"{self.namespace}.{endpoint}({', '.join(args)})"
        return f"try await check({self.number}, {call}, expected: {expected})"


def matrix(seed):
    routes = [
        ("/files/{path}", ["path"], "path"),
        ("/compare/{base}...{head}", ["base", "head"], "body"),
        ("/items/{id}", ["id"], "tag"),
        ("/albums/{slug}/photos", ["slug"], "encoder"),
    ]
    actions = [("get", "none"), ("delete", "none")]
    actions += list(itertools.product(["post", "put", "patch"], BODY_TYPES))
    combinations = itertools.product(["rest", "operations"], actions, routes)
    for n, (style, (method, body), (route, keys, query_key)) in enumerate(combinations, 1):
        rng = random.Random(f"{seed}/{n}")
        def sample():
            return "a" + "".join(rng.choices("xy9 /?#%é🐾", k=9)) + "b"
        values = {key: rng.randrange(1, 10000) if key == "id" else sample() for key in keys}
        query = sample() + "+&="
        value = sample() + ' +%&="\\' + "\n"
        yield Case(n, style, method, body, route, values,
                   [(query_key, [query, "again"] if query_key == "tag" else query)],
                   value, rng.choice(REPLIES), rng.choice([True, False]))
