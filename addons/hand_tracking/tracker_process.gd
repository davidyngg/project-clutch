extends RefCounted
## A child process whose output is read without blocking. Call poll() every
## frame; it returns the new output lines. request_stop() sends "stop" on the
## process's stdin, which python/launcher.py and python/setup_env.py treat as
## a clean stop.

var pid := -1
var exit_code := 0
var _io: FileAccess
var _err: FileAccess
var _pending := {}
var _running := false


func start(program: String, arguments: PackedStringArray) -> Error:
	var info := OS.execute_with_pipe(program, arguments, false)
	if info.is_empty():
		return FAILED
	pid = int(info["pid"])
	_io = info["stdio"]
	_err = info["stderr"]
	_pending = {_io: PackedByteArray(), _err: PackedByteArray()}
	_running = true
	return OK


func is_running() -> bool:
	return _running


## New complete output lines (stdout and stderr). When the process has ended
## the remaining output is returned and is_running() becomes false.
func poll() -> PackedStringArray:
	var lines := PackedStringArray()
	if _io == null:
		return lines
	var alive := OS.is_process_running(pid)
	for pipe in [_io, _err]:
		_read(pipe, lines, not alive)
	if not alive and _running:
		_running = false
		exit_code = OS.get_process_exit_code(pid)
		_io.close()
		_err.close()
		_io = null
		_err = null
	return lines


func _read(pipe: FileAccess, lines: PackedStringArray, flush: bool) -> void:
	var buffer: PackedByteArray = _pending[pipe]
	while true:
		var chunk := pipe.get_buffer(65536)
		if chunk.is_empty():
			break
		buffer.append_array(chunk)
	# Split on newline bytes so a character cut between two reads stays whole.
	var end := buffer.rfind(10)
	if end >= 0:
		for line in buffer.slice(0, end).get_string_from_utf8().split("\n"):
			lines.append(line.trim_suffix("\r"))
		buffer = buffer.slice(end + 1)
	if flush and not buffer.is_empty():
		lines.append(buffer.get_string_from_utf8())
		buffer = PackedByteArray()
	_pending[pipe] = buffer


func request_stop() -> void:
	if _io and _running:
		_io.store_string("stop\n")
		_io.flush()


func kill() -> void:
	if _running:
		OS.kill(pid)
