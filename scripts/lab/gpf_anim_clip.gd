class_name GpfAnimClip
extends RefCounted
# Parser and evaluator for GameplayFootball .anim files (100 Hz, 14-bone skeleton).
# Coordinates stay in raw GPF space (+X left, -Y forward, +Z up) so poses match
# GpfRuntimeNode / Animation::Apply 1:1 when placed under the match Actors basis.

const BONE_NAMES: Array[String] = [
	"player",
	"body",
	"middle",
	"neck",
	"left_shoulder",
	"left_elbow",
	"right_shoulder",
	"right_elbow",
	"left_thigh",
	"left_knee",
	"left_ankle",
	"right_thigh",
	"right_knee",
	"right_ankle",
]

# Exact rest offsets from build_gpf_rig.py / player.object (1.92 m reference model).
const BONE_OFFSETS := {
	"player": Vector3(0.0, 0.0, 0.0),
	"body": Vector3(0.0, 0.0, 0.96),
	"middle": Vector3(0.0, 0.0, 0.15),
	"neck": Vector3(0.0, -0.03, 0.50),
	"left_shoulder": Vector3(0.16, -0.01, 0.48),
	"left_elbow": Vector3(-0.01, 0.0, -0.33),
	"right_shoulder": Vector3(-0.16, -0.01, 0.48),
	"right_elbow": Vector3(0.01, 0.0, -0.33),
	"left_thigh": Vector3(0.087, 0.0, -0.01),
	"left_knee": Vector3(0.0, 0.0, -0.42),
	"left_ankle": Vector3(0.0, -0.04, -0.44),
	"right_thigh": Vector3(-0.087, 0.0, -0.01),
	"right_knee": Vector3(0.0, 0.0, -0.42),
	"right_ankle": Vector3(0.0, -0.04, -0.44),
}

const BONE_PARENTS := {
	"player": "",
	"body": "player",
	"middle": "body",
	"neck": "middle",
	"left_shoulder": "middle",
	"left_elbow": "left_shoulder",
	"right_shoulder": "middle",
	"right_elbow": "right_shoulder",
	"left_thigh": "body",
	"left_knee": "left_thigh",
	"left_ankle": "left_knee",
	"right_thigh": "body",
	"right_knee": "right_thigh",
	"right_ankle": "right_knee",
}

const DEFAULT_ANIM_DIRS := [
	"res://gpf_data/media/animations",
]

var file_path: String = ""
var display_name: String = ""
var category: String = ""
var is_mirrored: bool = false
var frame_count: int = 0

# bone_name -> Array of { "frame": int, "value": Vector3 | Quaternion }
var tracks: Dictionary = {}

# Football extension touch keyframes (usually 1 keyframe).
var touch_frame: int = -1
var touch_pos: Vector3 = Vector3.ZERO
var touch_keys: Array = []

# Parsed XML metadata tags (e.g. type, outgoing_retain_state, outgoing_special_state).
var meta: Dictionary = {}


static func find_default_anim_root() -> String:
	var env_root := OS.get_environment("GPF_DATA_ROOT")
	if not env_root.is_empty():
		var env_anim := env_root.path_join("media/animations")
		if DirAccess.dir_exists_absolute(env_anim):
			return env_anim
	for candidate in DEFAULT_ANIM_DIRS:
		var abs_path: String = candidate
		if candidate.begins_with("res://") or candidate.begins_with("user://"):
			abs_path = ProjectSettings.globalize_path(candidate)
		elif not candidate.is_absolute_path():
			abs_path = ProjectSettings.globalize_path("res://").path_join(candidate).simplify_path()
		if DirAccess.dir_exists_absolute(abs_path):
			return abs_path
	return ""


static func scan_directory(root_dir: String) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	if root_dir.is_empty() or not DirAccess.dir_exists_absolute(root_dir):
		return entries
	_scan_recursive(root_dir, root_dir, entries)
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["rel_path"]) < String(b["rel_path"])
	)
	return entries


static func _scan_recursive(root_dir: String, current_dir: String, out: Array[Dictionary]) -> void:
	var dir := DirAccess.open(current_dir)
	if dir == null:
		return
	dir.list_dir_begin()
	var item := dir.get_next()
	while not item.is_empty():
		if not item.begins_with("."):
			var full := current_dir.path_join(item)
			if dir.current_is_dir():
				_scan_recursive(root_dir, full, out)
			elif item.to_lower().ends_with(".anim"):
				var rel := full.replace("\\", "/")
				var prefix := root_dir.replace("\\", "/")
				if not prefix.ends_with("/"):
					prefix += "/"
				if rel.begins_with(prefix):
					rel = rel.substr(prefix.length())
				var slash := rel.find("/")
				var cat := rel.substr(0, slash) if slash >= 0 else "root"
				out.append({
					"path": full,
					"rel_path": rel,
					"category": cat,
					"name": rel.trim_suffix(".anim"),
				})
		item = dir.get_next()
	dir.list_dir_end()


static func load_from_file(path: String, label: String = "") -> GpfAnimClip:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var text := file.get_as_text()
	file.close()
	var clip := parse_text(text)
	clip.file_path = path
	clip.display_name = label if not label.is_empty() else path.get_file().trim_suffix(".anim")
	if clip.category.is_empty():
		clip.category = String(clip.meta.get("type", ""))
	return clip


static func parse_text(text: String) -> GpfAnimClip:
	var clip := GpfAnimClip.new()
	var lines := text.split("\n")
	var in_xml := false
	var current_tag := ""
	var max_frame := 0

	for raw_line in lines:
		var line := raw_line.strip_edges()
		if line.is_empty():
			continue
		if line.begins_with("<"):
			in_xml = true
		if in_xml:
			if line.begins_with("</"):
				current_tag = ""
			elif line.begins_with("<") and line.ends_with(">"):
				current_tag = line.substr(1, line.length() - 2).strip_edges()
			elif not current_tag.is_empty():
				clip.meta[current_tag] = line
			continue

		var parts := line.split(",")
		if parts.size() < 2:
			continue
		var track_name := parts[0].strip_edges()
		if track_name == "extension":
			# Format: extension,football,frame,x,y,z[,frame,x,y,z...]
			if parts.size() >= 6 and parts[1].strip_edges() == "football":
				var idx := 2
				while idx + 3 < parts.size():
					var f := int(float(parts[idx]))
					var p := Vector3(float(parts[idx + 1]), float(parts[idx + 2]), float(parts[idx + 3]))
					clip.touch_keys.append({"frame": f, "pos": p})
					if clip.touch_frame < 0:
						clip.touch_frame = f
						clip.touch_pos = p
					max_frame = maxi(max_frame, f)
					idx += 4
			continue

		var stride := 4 if track_name == "player" else 5
		var keys: Array = []
		var i := 1
		while i + stride - 1 < parts.size():
			var frame := int(float(parts[i]))
			max_frame = maxi(max_frame, frame)
			if track_name == "player":
				var pos := Vector3(float(parts[i + 1]), float(parts[i + 2]), float(parts[i + 3]))
				keys.append({"frame": frame, "value": pos})
			else:
				var q := Quaternion(
					float(parts[i + 1]),
					float(parts[i + 2]),
					float(parts[i + 3]),
					float(parts[i + 4])
				).normalized()
				keys.append({"frame": frame, "value": q})
			i += stride
		if not keys.is_empty():
			clip.tracks[track_name] = keys

	clip.frame_count = max_frame
	return clip


func mirrored() -> GpfAnimClip:
	# Exact port of blunted::Animation::Mirror() (animation.cpp:1246-1313).
	var m := GpfAnimClip.new()
	m.file_path = file_path
	m.display_name = display_name + " (mirror)"
	m.category = category
	m.is_mirrored = not is_mirrored
	m.frame_count = frame_count
	m.meta = meta.duplicate(true)

	for bone_name in tracks.keys():
		var target_name := String(bone_name)
		if target_name.begins_with("left_"):
			target_name = "right_" + target_name.substr(5)
		elif target_name.begins_with("right_"):
			target_name = "left_" + target_name.substr(6)

		var src_keys: Array = tracks[bone_name]
		var dst_keys: Array = []
		for k in src_keys:
			if target_name == "player":
				var v: Vector3 = k["value"]
				dst_keys.append({"frame": k["frame"], "value": Vector3(-v.x, v.y, v.z)})
			else:
				var q: Quaternion = k["value"]
				dst_keys.append({
					"frame": k["frame"],
					"value": Quaternion(q.x, -q.y, -q.z, q.w).normalized(),
				})
		m.tracks[target_name] = dst_keys

	m.touch_frame = touch_frame
	m.touch_pos = Vector3(-touch_pos.x, touch_pos.y, touch_pos.z)
	for tk in touch_keys:
		var p: Vector3 = tk["pos"]
		m.touch_keys.append({"frame": tk["frame"], "pos": Vector3(-p.x, p.y, p.z)})

	for tag in m.meta.keys():
		var val := String(m.meta[tag])
		if val.begins_with("left"):
			m.meta[tag] = "right" + val.substr(4)
		elif val.begins_with("right"):
			m.meta[tag] = "left" + val.substr(5)
	for vec_tag in ["balldirection", "incomingballdirection", "bumpdirection"]:
		if m.meta.has(vec_tag):
			var v := parse_vec3(String(m.meta[vec_tag]))
			m.meta[vec_tag] = "%.6f,%.6f,%.6f" % [-v.x, v.y, v.z]

	return m


func is_holdball() -> bool:
	return not String(meta.get("outgoing_retain_state", "")).is_empty()


func is_incoming_retain() -> bool:
	return not String(meta.get("incoming_retain_state", "")).is_empty()


func is_distribution() -> bool:
	return is_incoming_retain() and not is_holdball()


func drop_frame() -> int:
	return int(String(meta.get("drop_frame", "-1")))


func kick_bone() -> String:
	return String(meta.get("kick_bone", ""))


func is_drop_kick() -> bool:
	return is_distribution() and drop_frame() > 0 and not kick_bone().is_empty()


func retain_bone() -> String:
	return String(meta.get("outgoing_retain_state", ""))


func incoming_retain_bone() -> String:
	return String(meta.get("incoming_retain_state", ""))


func outgoing_special_state() -> String:
	return String(meta.get("outgoing_special_state", ""))


func ball_direction() -> Vector3:
	var raw := String(meta.get("balldirection", ""))
	if raw.is_empty():
		return Vector3(0.0, -1.0, 0.0)
	var v := parse_vec3(raw)
	return v.normalized() if v.length_squared() > 1e-6 else Vector3(0.0, -1.0, 0.0)


func incoming_ball_direction() -> Vector3:
	var raw := String(meta.get("incomingballdirection", ""))
	if raw.is_empty():
		return Vector3(0.0, 1.0, 0.0)
	var v := parse_vec3(raw)
	return v.normalized() if v.length_squared() > 1e-6 else Vector3(0.0, 1.0, 0.0)


func sample_root(frame_f: float) -> Vector3:
	var keys: Array = tracks.get("player", [])
	if keys.is_empty():
		return Vector3.ZERO
	var br := _bracket(keys, frame_f)
	var a: Vector3 = br["a"]["value"]
	var b: Vector3 = br["b"]["value"]
	return a.lerp(b, float(br["t"]))


func sample_rotation(bone_name: String, frame_f: float) -> Quaternion:
	if bone_name == "player":
		return Quaternion.IDENTITY
	var keys: Array = tracks.get(bone_name, [])
	if keys.is_empty():
		return Quaternion.IDENTITY
	var br := _bracket(keys, frame_f)
	var qa: Quaternion = br["a"]["value"]
	var qb: Quaternion = br["b"]["value"]
	var t: float = br["t"]
	if t <= 0.0:
		return qa.normalized()
	if qa.dot(qb) < 0.0:
		qb = -qb
	return qa.slerp(qb, t).normalized()


func sample_pose(frame_f: float) -> Dictionary:
	var pose := {}
	for bone_name in BONE_NAMES:
		if bone_name == "player":
			pose[bone_name] = {
				"pos": sample_root(frame_f),
				"rot": Quaternion.IDENTITY,
			}
		else:
			pose[bone_name] = {
				"pos": BONE_OFFSETS[bone_name],
				"rot": sample_rotation(bone_name, frame_f),
			}
	return pose


static func _bracket(keys: Array, frame_f: float) -> Dictionary:
	if frame_f <= float(keys[0]["frame"]):
		return {"a": keys[0], "b": keys[0], "t": 0.0}
	var last := keys.size() - 1
	if frame_f >= float(keys[last]["frame"]):
		return {"a": keys[last], "b": keys[last], "t": 0.0}
	for i in range(last):
		var fa := float(keys[i]["frame"])
		var fb := float(keys[i + 1]["frame"])
		if fa <= frame_f and frame_f <= fb:
			var span := fb - fa
			var t := 0.0 if span <= 1e-6 else (frame_f - fa) / span
			return {"a": keys[i], "b": keys[i + 1], "t": t}
	return {"a": keys[last], "b": keys[last], "t": 0.0}


static func parse_vec3(raw: String) -> Vector3:
	var parts := raw.split(",")
	if parts.size() < 3:
		return Vector3.ZERO
	return Vector3(float(parts[0]), float(parts[1]), float(parts[2]))
