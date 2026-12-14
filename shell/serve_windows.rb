# What werb-serve needs from Windows itself: random numbers, and a way to
# make everything it starts end when it ends.

module WinServe
  extend FFI::Library
  ffi_lib "kernel32"
  ffi_lib "advapi32"

  ffi_func :malloc, [:size_t], :ptr
  ffi_func :memset, [:ptr, :int, :size_t], :ptr
  ffi_func :rand_s, [:ptr], :int
  ffi_func :CreateJobObjectW, [:ptr, :ptr], :ptr
  ffi_func :SetInformationJobObject, [:ptr, :int, :ptr, :uint32], :bool
  ffi_func :AssignProcessToJobObject, [:ptr, :ptr], :bool
  ffi_func :GetCurrentProcess, [], :ptr
  ffi_read_u32 :number_at, 0
  ffi_write_u32 :set_limit_flags, 16
end

def random_hex
  number = WinServe.malloc(8)
  text = ""
  32.times do
    WinServe.rand_s(number)
    text += (WinServe.number_at(number) % 65_536 + 65_536).to_s(16)[1, 4]
  end
  text
end

# A job that ends its processes when its last handle closes. This process
# joins it and holds the only handle, so the server and whatever the server
# starts end with this process, however it ends.
def keep_with_this_process
  job = WinServe.CreateJobObjectW(nil, nil)
  limits = WinServe.malloc(144)
  WinServe.memset(limits, 0, 144)
  WinServe.set_limit_flags(limits, 0x2000) # end the processes when the job closes
  WinServe.SetInformationJobObject(job, 9, limits, 144)
  WinServe.AssignProcessToJobObject(job, WinServe.GetCurrentProcess)
end
