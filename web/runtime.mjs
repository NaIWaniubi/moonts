// Minimal MoonBit WASI host glue for the MoonTS browser demo.
export function createRuntime(module) {
  return {
    run(argv) {
      const state = { argv: argv || ["moonts-web", "demo", "120"], stdout: [], stderr: [], exitCode: null, instance: null };
      const imports = {
        wasi_snapshot_preview1: new Proxy({
          fd_write(fd, iovs, iovsLen, nwrittenPtr) {
            const memory = state.instance.exports.memory;
            const view = new DataView(memory.buffer);
            const sink = fd === 2 ? state.stderr : state.stdout;
            let total = 0;
            for (let i = 0; i < iovsLen; i++) {
              const ptr = view.getUint32(iovs + i * 8, true);
              const len = view.getUint32(iovs + i * 8 + 4, true);
              const bytes = new Uint8Array(memory.buffer, ptr, len);
              for (let j = 0; j < len; j++) sink.push(bytes[j]);
              total += len;
            }
            view.setUint32(nwrittenPtr, total, true);
            return 0;
          },
          clock_time_get(clockId, _precision, timePtr) {
            const memory = state.instance.exports.memory;
            const view = new DataView(memory.buffer);
            let nanoseconds;
            if (clockId === 1 && typeof performance !== "undefined") {
              nanoseconds = BigInt(Math.round(performance.now() * 1_000_000));
            } else if (clockId === 1 && typeof process !== "undefined") {
              nanoseconds = process.hrtime.bigint();
            } else {
              nanoseconds = BigInt(Date.now()) * 1_000_000n;
            }
            view.setBigUint64(timePtr, nanoseconds, true);
            return 0;
          },
          // New MoonBit toolchains emit WASI argv/env imports; pass the real
          // argv through so the demo protocol keeps working.
          args_sizes_get(argcPtr, bufSizePtr) {
            const encoder = new TextEncoder();
            state.argvEncoded = state.argv.map((arg) => encoder.encode(arg));
            const size = state.argvEncoded.reduce((sum, bytes) => sum + bytes.length + 1, 0);
            const memory = state.instance.exports.memory;
            const view = new DataView(memory.buffer);
            view.setUint32(argcPtr, state.argvEncoded.length, true);
            view.setUint32(bufSizePtr, size, true);
            return 0;
          },
          args_get(argvPtr, bufPtr) {
            if (!state.argvEncoded) {
              const encoder = new TextEncoder();
              state.argvEncoded = state.argv.map((arg) => encoder.encode(arg));
            }
            const memory = state.instance.exports.memory;
            const view = new DataView(memory.buffer);
            const bytes = new Uint8Array(memory.buffer);
            let cursor = bufPtr;
            for (let i = 0; i < state.argvEncoded.length; i++) {
              view.setUint32(argvPtr + i * 4, cursor, true);
              bytes.set(state.argvEncoded[i], cursor);
              cursor += state.argvEncoded[i].length;
              bytes[cursor] = 0;
              cursor += 1;
            }
            return 0;
          },
          environ_sizes_get(countPtr, bufSizePtr) {
            const view = new DataView(state.instance.exports.memory.buffer);
            view.setUint32(countPtr, 0, true);
            view.setUint32(bufSizePtr, 0, true);
            return 0;
          },
          environ_get(_environPtr, _bufPtr) { return 0; },
          fd_read(_fd, _iovs, _iovsLen, nreadPtr) {
            new DataView(state.instance.exports.memory.buffer).setUint32(nreadPtr, 0, true);
            return 0;
          },
          fd_close(_fd) { return 0; },
          fd_seek(_fd, _offset, _whence, _newoffsetPtr) { return 0; },
          fd_fdstat_get(_fd, _statPtr) { return 0; },
          fd_prestat_get(_fd, _prestatPtr) { return 8; },
          fd_prestat_dir_name(_fd, _pathPtr, _len) { return 8; },
          path_open() { return 8; },
          clock_res_get(_id, _resPtr) { return 0; },
          random_get(bufPtr, len) {
            const bytes = new Uint8Array(state.instance.exports.memory.buffer, bufPtr, len);
            if (globalThis.crypto && globalThis.crypto.getRandomValues) globalThis.crypto.getRandomValues(bytes);
            else bytes.fill(0);
            return 0;
          },
          poll_oneoff(_inPtr, _outPtr, _nsubscriptions, _neventsPtr) { return 0; },
          sched_yield() { return 0; },
          proc_exit(code) { state.exitCode = code; throw { __moonts_exit: code }; },
        }, { get(target, prop) { return prop in target ? target[prop] : () => 0; } }),
        __moonbit_sys_unstable: {
          exit(code) {
            state.exitCode = code;
            throw { __moonts_exit: code };
          },
        },
        __moonbit_time_unstable: {
          instant_now() {
            const started = typeof performance !== "undefined"
              ? performance.now()
              : Number(process.hrtime.bigint()) / 1_000_000;
            return { started };
          },
          instant_elapsed_as_secs_f64(handle) {
            const now = typeof performance !== "undefined"
              ? performance.now()
              : Number(process.hrtime.bigint()) / 1_000_000;
            return (now - handle.started) / 1000;
          },
        },
        __moonbit_fs_unstable: {
          begin_create_string() { return { chars: [] }; },
          string_append_char(handle, ch) { handle.chars.push(ch); },
          finish_create_string(handle) {
            let value = "";
            for (const ch of handle.chars) value += String.fromCharCode(ch);
            return value;
          },
          begin_read_string(value) { return { value, index: 0 }; },
          string_read_char(handle) {
            return handle.index < handle.value.length ? handle.value.charCodeAt(handle.index++) : -1;
          },
          finish_read_string(_handle) {},
          begin_read_byte_array(bytes) { return { bytes, index: 0 }; },
          byte_array_read_byte(handle) {
            return handle.index < handle.bytes.length ? handle.bytes[handle.index++] : -1;
          },
          finish_read_byte_array(_handle) {},
          begin_read_string_array(values) { return { values, index: 0 }; },
          string_array_read_string(handle) {
            return handle.index < handle.values.length ? handle.values[handle.index++] : "ffi_end_of_/string_array";
          },
          finish_read_string_array(_handle) {},
          args_get() { return state.argv; },
          read_file_to_bytes_new(_path) { return -1; },
          get_file_content() { return new Uint8Array(); },
          get_error_message() { return "no filesystem in MoonTS demo"; },
        },
      };
      // New toolchains may add imports to the __moonbit_* host modules; keep
      // unknown members callable so instantiation never fails on toolchain drift.
      const withFallback = (target) => new Proxy(target, {
        get(t, p) { return p in t ? t[p] : () => 0; },
      });
      imports.__moonbit_sys_unstable = withFallback(imports.__moonbit_sys_unstable);
      imports.__moonbit_time_unstable = withFallback(imports.__moonbit_time_unstable);
      imports.__moonbit_fs_unstable = withFallback(imports.__moonbit_fs_unstable);
      state.instance = new WebAssembly.Instance(module, imports);
      try {
        state.instance.exports._start();
      } catch (error) {
        if (!error || error.__moonts_exit === undefined) throw error;
      }
      const decoder = new TextDecoder();
      return {
        stdout: decoder.decode(Uint8Array.from(state.stdout)),
        stderr: decoder.decode(Uint8Array.from(state.stderr)),
        exitCode: state.exitCode,
      };
    },
  };
}
