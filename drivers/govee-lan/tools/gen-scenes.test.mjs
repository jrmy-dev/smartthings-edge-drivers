import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { SCENE_NAMES, generate, isUpToDate, pickScenes, scenePackets } from "./gen-scenes.mjs";

const cat = JSON.parse(
  readFileSync(fileURLToPath(new URL("./catalogue/h80c4.json", import.meta.url)), "utf8"),
);

// Packets captured from the Govee app driving the lights.
test("classic_christmas_matches_the_lights", () => {
  const s = pickScenes(cat, ["Classic Christmas"])[0];
  assert.equal(s.code, 34034);
  assert.deepEqual(s.packets, [
    "owABBwIDKQAC/xkAAf9yAf4UFBo=",
    "owEBABQG/38A/9aS////SYoA/0k=",
    "owJPANEfAAAAgAAAgAMgAAL/Gec=",
    "owMAAf9lA/4UFAMAFAP/fwD/1ns=",
    "owSS/08AAACAAgD5AhoAAAABAOc=",
    "owUBPj4AABQUAwAUAf9/AAAAgLE=",
    "o/8CAPkBAAAAAAAAAAAAAAAAAKY=",
    "MwUE8oQAAAAAAAAAAAAAAAAAAEQ=",
  ]);
});

test("rainbow_is_one_packet", () => {
  const s = pickScenes(cat, ["Rainbow"])[0];
  assert.equal(s.code, 22);
  assert.deepEqual(s.packets, ["MwUEFgAAAAAAAAAAAAAAAAAAACQ="]);
});

test("a_scene_without_param_is_only_the_code_packet", () => {
  assert.deepEqual(scenePackets(22, ""), ["MwUEFgAAAAAAAAAAAAAAAAAAACQ="]);
});

test("every_packet_is_20_bytes_with_xor", () => {
  const scenes = pickScenes(cat, SCENE_NAMES);
  assert.equal(scenes.length, 11);
  for (const s of scenes) {
    for (const p of s.packets) {
      const b = Buffer.from(p, "base64");
      assert.equal(b.length, 20, s.name);
      assert.equal(b.subarray(0, 19).reduce((x, y) => x ^ y, 0), b[19], s.name);
    }
  }
});

test("scenes_keep_the_listed_order", () => {
  const scenes = pickScenes(cat, SCENE_NAMES);
  assert.deepEqual(scenes.map((s) => s.name), SCENE_NAMES);
  assert.ok(!SCENE_NAMES.some((name) => name.endsWith(" B")), "no mapped scene");
});

const synthetic = (scenes) => ({ data: { categories: [{ scenes }] } });

test("duplicate_names_keep_the_first", () => {
  const syn = synthetic([
    { sceneName: "X", lightEffects: [{ sceneCode: 1, scenceParam: "" }] },
    { sceneName: "X", lightEffects: [{ sceneCode: 2, scenceParam: "" }] },
  ]);
  assert.equal(pickScenes(syn, ["X"])[0].code, 1);
});

test("first_light_effect_is_used", () => {
  const syn = synthetic([
    { sceneName: "X", lightEffects: [{ sceneCode: 1, scenceParam: "" }, { sceneCode: 2, scenceParam: "" }] },
  ]);
  assert.equal(pickScenes(syn, ["X"])[0].code, 1);
});

test("non_breaking_space_is_normalized", () => {
  const syn = synthetic([{ sceneName: "Let It  Snow ", lightEffects: [{ sceneCode: 7, scenceParam: "" }] }]);
  assert.equal(pickScenes(syn, ["Let It Snow"])[0].code, 7);
});

test("missing_scene_name_throws", () => {
  assert.throws(() => pickScenes(cat, ["Nope"]), /scene not in catalogue: Nope/);
});

test("a_scene_named_like_the_no_scene_mode_throws", () => {
  const syn = synthetic([{ sceneName: "None", lightEffects: [{ sceneCode: 1, scenceParam: "" }] }]);
  assert.throws(() => pickScenes(syn, ["None"]), /clashes with the no-scene mode/);
});

test("committed_scenes_lua_is_up_to_date", () => {
  const target = fileURLToPath(new URL("../src/scenes.lua", import.meta.url));
  assert.ok(isUpToDate(target, generate()));
  const run = spawnSync(process.execPath, [fileURLToPath(new URL("./gen-scenes.mjs", import.meta.url)), "--check"]);
  assert.equal(run.status, 0, run.stderr.toString());
});

test("check_detects_a_stale_or_missing_file", () => {
  const dir = mkdtempSync(join(tmpdir(), "scenes-"));
  const file = join(dir, "scenes.lua");
  const lua = generate();
  assert.equal(isUpToDate(file, lua), false, "missing");
  writeFileSync(file, lua.replace('"Winter"', '"Winters"'));
  assert.equal(isUpToDate(file, lua), false, "stale name");
  writeFileSync(file, lua);
  assert.equal(isUpToDate(file, lua), true, "fresh");
});
