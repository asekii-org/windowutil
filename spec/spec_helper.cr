require "spec"
require "../src/windowutil"

module WaylandSpec
  def self.u32(bytes : Bytes, offset : Int) : UInt32
    bytes[offset].to_u32 |
      (bytes[offset + 1].to_u32 << 8) |
      (bytes[offset + 2].to_u32 << 16) |
      (bytes[offset + 3].to_u32 << 24)
  end

  def self.put_u32(bytes : Bytes, offset : Int, value : UInt32) : Nil
    bytes[offset] = value.to_u8!
    bytes[offset + 1] = (value >> 8).to_u8!
    bytes[offset + 2] = (value >> 16).to_u8!
    bytes[offset + 3] = (value >> 24).to_u8!
  end

  def self.event(id : UInt32, opcode : UInt16, payload : UInt32? = nil) : Bytes
    size = payload ? 12 : 8
    bytes = Bytes.new(size)
    put_u32(bytes, 0, id)
    put_u32(bytes, 4, (size.to_u32 << 16) | opcode)
    put_u32(bytes, 8, payload) if payload
    bytes
  end

  def self.registry_global(id : UInt32, name : UInt32, interface : String, version : UInt32) : Bytes
    string = interface.to_slice
    padded = (string.size + 1 + 3) & ~3
    size = 8 + 4 + 4 + padded + 4
    bytes = Bytes.new(size)
    put_u32(bytes, 0, id)
    put_u32(bytes, 4, (size.to_u32 << 16) | 0_u32)
    put_u32(bytes, 8, name)
    put_u32(bytes, 12, (string.size + 1).to_u32)
    bytes[16, string.size].copy_from(string)
    put_u32(bytes, 16 + padded, version)
    bytes
  end
end
