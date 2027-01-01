"""Exercise actual CLI processes and the stdio protocol. Never open an installed app."""

import json
import pathlib
import select
import shutil
import subprocess
import sys
import tempfile
import uuid

binary = sys.argv[1]
apps = ("notes", "tasks", "journal")
full = [item for app in apps for item in ("--grant", app + ":destructive")]


def cli(root, *args, ok=True, stdin=None, raw=False):
    p = subprocess.run(
        [binary, "--root", str(root), *args],
        text=True,
        input=stdin,
        capture_output=True,
        timeout=20,
    )
    assert (p.returncode == 0) == ok, (args, p.returncode, p.stderr, p.stdout[:500])
    if ok:
        return p.stdout if raw else json.loads(p.stdout)
    assert p.returncode == 1 and json.loads(p.stderr)["error"], (args, p.stderr)


class Client:
    def __init__(self, root, flags, owner=False):
        self.proc = subprocess.Popen(
            [binary, "--apps" if owner else "--root", str(root), *flags, "mcp"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
        )
        self.seq = 0
        hello = self.rpc(
            "initialize",
            {
                "protocolVersion": "2025-11-25",
                "capabilities": {},
                "clientInfo": {"name": "test", "version": "1"},
            },
        )
        assert hello["capabilities"]["resources"]["subscribe"]
        self.rpc("notifications/initialized", {}, notify=True)
        self.tools = {t["name"]: t for t in self.rpc("tools/list")["tools"]}
        for tool in self.tools.values():
            schema = tool["inputSchema"]
            assert (
                schema["type"] == "object" and schema["additionalProperties"] is False
            )
            assert '"enum": null' not in json.dumps(schema)

    def read(self):
        assert select.select([self.proc.stdout], [], [], 10)[0], "MCP timed out"
        return json.loads(self.proc.stdout.readline())

    def rpc(self, method, params=None, notify=False, fail=False):
        msg = {"jsonrpc": "2.0", "method": method, "params": params or {}}
        if not notify:
            self.seq += 1
            msg["id"] = self.seq
        print(json.dumps(msg), file=self.proc.stdin, flush=True)
        if notify:
            return
        out = self.read()
        assert out["id"] == self.seq, out
        result = out.get("result", {})
        assert bool(out.get("error") or result.get("isError")) == fail, (msg, out)
        return result

    def call(self, tool, fail=False, **kw):
        return self.rpc("tools/call", {"name": tool, "arguments": kw}, fail=fail).get(
            "structuredContent"
        )

    def close(self):
        self.proc.stdin.close()
        assert self.proc.wait(timeout=8) == 0


def uid():
    return str(uuid.uuid4()).upper()


def exercise(root, protocol, catalog, signed_specs=None):
    client = Client(root, full, owner=bool(signed_specs)) if protocol else None
    if client:
        assert set(client.tools) == {
            s["tool"] for s in list(catalog.values()) + (signed_specs or [])
        }
        for spec in catalog.values():
            assert client.tools[spec["tool"]]["inputSchema"] == spec["inputSchema"]
    covered = set()
    for app in apps:

        def run(op, fail=False, **args):
            spec = catalog[app, op]
            if client:
                value = client.call(spec["tool"], fail=fail, **args)
            else:
                value = cli(
                    root,
                    *full,
                    app,
                    op,
                    "--input",
                    "-",
                    ok=not fail,
                    stdin=json.dumps(args),
                )
            if not fail:
                covered.add((app, op))
            return value

        print("MCP" if protocol else "CLI", app, flush=True)
        key = run(
            "group",
            name="Work",
            kind={"notes": "folder", "tasks": "project", "journal": "journal"}[app],
        )["row"]["id"]
        assert run("input", body="메모 !high", surface="body")["title"] == "메모 !high"
        today = "2026-12-27"
        activity = dict(day=today, tracking="habit", name="Read")
        tracked = run("tracking", today=today, rows=[activity])
        assert tracked["habits"][0]["done"] and tracked["habits"][0]["streak"] == 1
        tag = run("group", name="daily", kind="tag")["row"]["id"]
        data = {"body": "한글 Hello", "fields": {"collectionID": key, "tagIDs": [tag]}}
        if app != "journal":
            data["title"] = "Example"
        if app == "tasks":
            data["fields"]["planned"] = "today"
        if app == "journal":
            data["fields"]["mood"] = "Good"
        row = run("create", **data)["row"]
        item = row["id"]
        graph_props = catalog[app, "graph"]["inputSchema"]["properties"]
        assert graph_props["depth"]["maximum"] == 12
        assert ("dependencies" in graph_props["projection"]["enum"]) == (app == "tasks")
        graph = run("graph", focus=item, depth=2)["rows"][0]
        assert [node["id"] for node in graph["nodes"]] == [item]
        assert graph["edges"] == []
        run("graph", focus=item, depth=13, fail=True)
        assert run("dailySummary", date="today")["count"] == 1
        if app == "journal":
            assert (
                run("appendDay", body="day two", date="tomorrow")["row"]["body"]
                == "day two"
            )
            assert (
                run("appendDay", body="again", date="tomorrow")["row"]["body"]
                == "day two\nagain"
            )

        def target():
            return {"id": item, "revision": run("get", id=item)["row"]["revision"]}

        assert item in [r["id"] for r in run("list")["rows"]]
        assert run("search", data="한글")["rows"][0]["id"] == item
        assert run("filter", filter={"tag": tag})["rows"] == [item]
        assert run("load")["paths"][key] == "Work"
        assert run("libraryStatus")["dataStatus"].startswith("integrity=ok")
        assert "version" in run("generation")
        run("append", **target(), body="second")
        run("update", **target(), fields={"body": "Revised text"})
        run("update", id=item, revision=1, fields={"body": "lost update"}, fail=True)
        assert run("get", id=item)["row"]["body"] == "Revised text"
        assert run("versions", id=item)["rows"]
        assert (
            run("previewVersion", **target(), version=1)["rows"][0]["body"]
            == data["body"]
        )
        run("restoreVersion", **target(), version=1)
        token = run("organize", command="untag", name=tag, targets=[target()])["name"]
        run("reverseSelection", data=token)
        assert tag in run("get", id=item)["row"]["tagIDs"]
        assert run("exportGroups", names=[item])["groups"]
        blob = "YWJj"
        file = run("fileKey", payload=blob)["name"]
        body = f"hello [a.txt](haru-file:{file})"
        run("update", **target(), fields={"body": body}, media={file: blob})
        assert run("file", name=file)["payload"] == blob
        run("recognize", name=file, data="recognized words")
        assert run("recognized", name=file)["name"] == "recognized words"
        assert run("exportFiles", bodies=[body])["media"][file] == blob
        assert run("markdown", targets=[target()])["media"]
        source = json.dumps([{"id": uid(), "title": "Captured", "body": "abcd"}])
        run("migrationPlan", names=[], data=source)
        run("capture", data=source)
        run("fold", body="# Title\nbody", caret=0)
        run("sections", body="# Title\nbody")
        run("occurrence", body="abc", query="b")
        run("statistics", body="abc")
        run("editText", command="heading", body="abc", location=0)
        anchor = uuid.uuid4().hex
        linked = run("editText", command="linkBlock", body="한🌱", location=0, label=anchor)
        assert linked["anchor"] == anchor
        moved = "abc\n" + linked["body"]
        block = run("editText", command="findBlock", body=moved, location=0, label=anchor)
        assert (block["location"], block["length"]) == (4, 3)
        run("decorations", body="**abc**")
        run("outline", body="# Heading")
        run("shiftList", body="- abc\n- xyz", line=1, inward=True)
        run("normalizeLists", body="1. a\n1. b", before="1. a")
        run("listMarker", line="- abc")
        if app == "notes":
            run("noteOrder", mode="title", rows=[row])
            run("extract", **target(), location=0, length=5)
            assert run("related", id=item)["rows"][0]["outgoing"]
            assert run("graph", focus=item, direction="outgoing")["rows"][0]["edges"]
        elif app == "journal":
            assert run("list", date="today")["rows"]
            run("journalReview", name=key, boundaries=[0, 2000000000], mood="Good")
        else:
            assert run("list", view="today")["rows"][0]["id"] == item
            plan = run("schedule", scope="All", rows=[row, {"id": "free", "estimate": 45}],
                       dayEnd=7200, includeClosed=True,
                       availability={"start": 0, "end": 7200, "zone": "UTC",
                                     "busy": [{"start": 0, "end": 600}]})
            assert plan["suggestedDates"] == {
                "free": {"kind": "timeRange", "zone": "UTC", "start": 600, "end": 3300}
            }, plan
            run("review", dayStart=0, dayEnd=2000000000)
            run("calendarBlock", **target(), dayStart=500, minutes=30)
            run("captureTitles", body="- one\n- two")
            capture = dict(body="Review ~Work #daily !높음 내일 오후 3시", zone="Asia/Seoul")
            preview = run("capturePreview", **capture)
            assert preview["title"] == "Review", preview
            created = run("captureTask", **capture)["row"]
            assert created["title"] == "Review" and created["collectionID"] == key
            assert created["tagIDs"] == [tag] and created["priority"] == 3
            assert created["taskDate"] == preview["fields"]["taskDate"]
            spoken = run("spokenTasks", body="전화. Clean.")
            assert (spoken["result"] if client else spoken) == ["전화", "Clean"]
            phases = run("focusPhases", start=0, minutes=25)
            if client:
                phases = phases["result"]
            assert len(phases) == 8 and phases[7]["end"] == 7800
            csv = "Title,List Name,Status\nReview,Personal,1"
            assert run("tickTick", zone="UTC", body=csv)["rows"][0]["closed"]
            assert run("importTickTick", body=csv, parseZone="UTC")["name"] == "1"
            localized = run("capturePreview", body="Review cada lunes a las 15:30 recuérdame 10 minutos antes", locale="es-ES", zone="Europe/Madrid")
            assert localized["title"] == "Review", localized
            fields = localized["fields"]
            assert fields["recurrence"]["unit"] == "week"
            assert fields["taskDate"]["start"] - fields["reminder"] == 600
            us = run("input", body="Appointment 03/04/2027", surface="capture", locale="en-US")
            gb = run("input", body="Appointment 03/04/2027", surface="capture", locale="en-GB")
            assert gb["fields"]["taskDate"]["start"] - us["fields"]["taskDate"]["start"] == 30 * 86400
            run("taskChange", targets=[target()], command="priority", value=2)
            run("duplicate", **target())
            run("restructure", **target(), command="copyTree")
            run(
                "project",
                command="duplicate",
                projectID=key,
                revision=1,
                name="New project",
            )
            run("createTasks", data=json.dumps([dict(row, id=uid())]))
            ref = {"domain": "Notes", "id": uid()}
            run("organize", command="link", targets=[target()], data=json.dumps(ref))
            assert run("previews", source=ref)["rows"][0]["id"] == item
            run("toggle", source=ref, **target())
            run("toggle", source=ref, **target())
            run("complete", **target())
            run("complete", fail=True, **target())
            assert item in [r["id"] for r in run("list", view="done")["rows"]]
        run("capturePlan", body="tomorrow review")
        add = dict(requestID=uid(), body="Quick capture")
        if app == "tasks":
            add.update(body="Quick capture !high tomorrow", parseZone="Asia/Seoul")
        quick = run("quickAdd", **add)
        assert quick["changed"] and not run("quickAdd", **add)["changed"]
        if app == "tasks":
            assert quick["rows"][0]["priority"] == 3
            # Exercise the same boundary through real CLI and MCP requests.
            parent = quick["rows"][0]["id"]
            for depth in range(1, 7):
                parent = run("create", title=f"Depth {depth}", fields={"parentID": parent})["row"]["id"]
            run("create", title="Too deep", fields={"parentID": parent}, fail=True)
            other_task = run("create", title="Independent task")["row"]
            run("update", id=other_task["id"], revision=other_task["revision"],
                fields={"parentID": parent}, fail=True)
            assert not run("get", id=other_task["id"])["row"].get("parentID")
        archive = run("backup")
        assert archive["items"] and archive["media"][file] == blob
        run(
            "importArchive",
            data=json.dumps(dict(archive, items=[], groups=[], media={})),
        )
        assert run("audit")["rows"][0]["actor"] == (
            "mcp:local" if client else "cli:local"
        )
        other = root / "restored"
        cli(other, *full, app, "importArchive", "-", stdin=json.dumps(archive))
        assert (
            cli(other, *full, app, "get", item)["row"]["body"]
            == run("get", id=item)["row"]["body"]
        )
    assert covered == set(catalog), set(catalog) - covered
    print("PASS", len(covered), "app operations")
    if client:
        client.close()


def restrictions(root):
    cli(root, "journal", "list", ok=False)
    cli(root, "mcp", ok=False)
    gid = cli(root, "notes", "group", "--input", '{"kind":"folder","name":"Scoped"}')[
        "row"
    ]["id"]
    outsider = cli(root, "notes", "create", "outside")["row"]
    scoped = Client(root, ["--grant", "notes:write:" + gid])
    assert not any(name.startswith(("tasks_", "journal_")) for name in scoped.tools)
    assert not scoped.rpc("resources/list").get("resources")
    for name in [
        "notes_backup",
        "notes_load",
        "notes_file",
        "notes_sync_import",
        "notes_save",
        "journal_list",
    ]:
        scoped.call(name, fail=True)
    scoped.call("notes_get", id=outsider["id"], fail=True)
    scoped.call("notes_create", body="oops", fields={"collectionID": None}, fail=True)
    scoped.call("notes_create", body="oops", path="/tmp/not-used", fail=True)
    scoped.call("notes_create", body="oops", action="save", fail=True)
    inside = scoped.call("notes_create", body="inside")["row"]
    target = {"id": inside["id"], "revision": 1}
    scoped.call("notes_organize", command="move", targets=[target], fail=True)
    scoped.call("notes_organize", command="trash", targets=[target], fail=True)
    assert scoped.call("notes_list")["rows"] == [inside]
    assert not scoped.call("notes_search", data="outside")["rows"]
    assert scoped.call("notes_get", id=inside["id"])["row"]["revision"] == 1
    scoped.close()
    assert len(cli(root, "notes", "audit")["rows"]) == 3
    ro = Client(root, ["--grant", "notes:read"])
    ro.call("notes_create", body="oops", fail=True)
    uri = ro.rpc("resources/list")["resources"][0]["uri"]
    ro.rpc("resources/read", {"uri": uri})
    ro.rpc("resources/subscribe", {"uri": uri})
    cli(root, "notes", "append", inside["id"], "--stdin", stdin="next")
    assert ro.read()["method"] == "notifications/resources/updated"
    ro.rpc("resources/unsubscribe", {"uri": uri})
    ro.close()
    assert "next" in cli(
        root, "notes", "get", inside["id"], "--format", "markdown", raw=True
    )
    cli(root, "tasks", "create", "first", "--planned", "today")
    assert cli(root, "tasks", "list", "--view", "today")["total"] == 1
    assert cli(root, "summary", "--all")["Tasks"]["count"] == 1
    cli(root, "notes", "create", "--fields", "[]", ok=False)
    assert len(cli(root, "search", "outside", "--all")["Notes"]["rows"]) == 1
    cli(root, "export", "--all", "--output", str(root / "backup"), raw=True)
    assert not (root / "Journal").exists()
    print("PASS scoped access, audit, rollback, subscriptions and CLI shortcuts")


with tempfile.TemporaryDirectory(prefix="haru-contracts-") as directory:
    base = pathlib.Path(directory)
    catalog = {
        (s["app"].lower(), s["action"]): s
        for s in cli(base, "schema")
        if not s["signedApp"]
    }
    exercise(base / "cli", False, catalog)
    exercise(base / "mcp", True, catalog)
    restrictions(base / "grants")

    if len(sys.argv) > 2:
        root = base / "swift"
        for app in apps:
            name = "Haru" + app.capitalize()
            folder = root / (name + ".app") / "Contents" / "MacOS"
            folder.mkdir(parents=True)
            shutil.copy2(sys.argv[2], folder / name)
        signed_specs = [s for s in cli(base, "schema") if s["signedApp"]]
        exercise(root, True, catalog, signed_specs)
        print("PASS encrypted Swift owner pipes and native model decoding")
