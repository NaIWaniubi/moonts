// Minimal MoonBit WASI host glue for the MoonTS browser demo.
export function createRuntime(module) {
  return {
    run(argv) {
      const state = { argv: argv || ["moonts-web", "demo", "120"], stdout: [], stderr: [], exitCode: null, instance: null };
      const imports = {
        wasi_snapshot_preview1: {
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
        },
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
