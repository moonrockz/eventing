///|
/// Typed codec errors raised when encoding or decoding IndexedDB keys and records.
#derive(Eq, Debug)
pub suberror IndexedDbCodecError {
  InvalidKeyLength(expected~ : Int32, actual~ : Int32)
  NegativeKey(value~ : Int64)
  NegativeKeyBytes
  InvalidCommitRange(
    first~ : @eventing.GlobalPosition,
    last~ : @eventing.GlobalPosition,
  )
  InvalidRecord(reason~ : String)
}

///|
/// Encodes a non-negative `Int64` into an 8-byte unsigned big-endian key so IndexedDB
/// byte-order comparisons preserve exact 64-bit integer order beyond `2^53 - 1`.
pub fn encode_int64_key(value : Int64) -> Bytes raise IndexedDbCodecError {
  guard value >= 0L else { raise NegativeKey(value~) }
  let arr = FixedArray::make(8, b'\x00')
  arr[0] = ((value >> 56) & 0xffL).to_byte()
  arr[1] = ((value >> 48) & 0xffL).to_byte()
  arr[2] = ((value >> 40) & 0xffL).to_byte()
  arr[3] = ((value >> 32) & 0xffL).to_byte()
  arr[4] = ((value >> 24) & 0xffL).to_byte()
  arr[5] = ((value >> 16) & 0xffL).to_byte()
  arr[6] = ((value >> 8) & 0xffL).to_byte()
  arr[7] = (value & 0xffL).to_byte()
  Bytes::from_array(arr)
}

///|
/// Decodes an 8-byte unsigned big-endian key back into a non-negative `Int64`.
pub fn decode_int64_key(bytes : Bytes) -> Int64 raise IndexedDbCodecError {
  guard bytes.length() == 8 else {
    raise InvalidKeyLength(expected=8, actual=bytes.length())
  }
  guard bytes[0].to_int() < 0x80 else { raise NegativeKeyBytes }
  let mut acc : Int64 = 0L
  for i in 0..<8 {
    acc = (acc << 8) | bytes[i].to_int().to_int64()
  }
  acc
}

///|
/// Returns the minimum 8-byte non-negative `Int64` key (`0L`).
pub fn min_int64_key() -> Bytes {
  Bytes::from_array([
    b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
  ])
}

///|
/// Returns the maximum 8-byte non-negative `Int64` key (`Int64::max_value`).
pub fn max_int64_key() -> Bytes {
  Bytes::from_array([
    b'\x7f', b'\xff', b'\xff', b'\xff', b'\xff', b'\xff', b'\xff', b'\xff',
  ])
}

///|
/// Unsigned byte-lexicographical comparison matching IndexedDB binary key ordering.
pub fn compare_key_bytes(a : Bytes, b : Bytes) -> Int32 {
  let min_len = if a.length() < b.length() { a.length() } else { b.length() }
  for i in 0..<min_len {
    let ba = a[i].to_int()
    let bb = b[i].to_int()
    if ba < bb {
      return -1
    }
    if ba > bb {
      return 1
    }
  }
  if a.length() < b.length() {
    -1
  } else if a.length() > b.length() {
    1
  } else {
    0
  }
}

///|
/// Encodes a `GlobalPosition` into its canonical 8-byte big-endian IndexedDB key.
pub fn global_position_key(position : @eventing.GlobalPosition) -> Bytes {
  encode_int64_key(position.to_int64()) catch {
    _ => min_int64_key()
  }
}

///|
/// Encodes a `StreamVersion` into its canonical 8-byte big-endian IndexedDB key.
pub fn stream_version_key(version : @eventing.StreamVersion) -> Bytes {
  encode_int64_key(version.to_int64()) catch {
    _ => min_int64_key()
  }
}
