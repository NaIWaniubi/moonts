#borrow(path)
extern "C" fn sync_directory_ffi(path : Bytes, path_length : Int) -> Int = "moonts_sync_directory"

/// Sync directory entries after an atomic rename or file creation.
pub fn sync_directory(path : String) -> Int {
  let bytes = @utf8.encode(path)
  sync_directory_ffi(bytes, bytes.length())
}
