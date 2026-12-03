const std = @import("std");

const win = std.os.windows;

var args_buff: [16 * 1024]u16 = undefined;
var file_buff: [16 * 1024]u16 = undefined;

var io_buffer: [16 * 1024]u8 = undefined;

pub export fn wWinMainCRTStartup() callconv(.winapi) u32 {
    var iterator: WindowsArgsIterator = .{
        .buffer = &args_buff,
        .input = win.peb().ProcessParameters.CommandLine.sliceZ(),
    };
    _ = iterator.next() orelse return 1;

    var reader: FileReader = .{
        .handle = undefined,
        .buffer = &io_buffer,
    };

    brk: switch (enum { next_file, next_chunk, file_open_error, close_file }.next_file) {
        .next_file => {
            const file_path = iterator.next() orelse break :brk;

            var raw_path: win.UNICODE_STRING = .{ .Buffer = &file_buff, .Length = file_buff.len * @sizeOf(u16), .MaximumLength = file_buff.len * @sizeOf(u16) };
            var file_name: ?[*:0]u16 = null;
            const result = RtlDosPathNameToNtPathName_U_WithStatus(
                file_path.ptr,
                &raw_path,
                &file_name,
                null,
            );

            if (result != .SUCCESS) {
                continue :brk .file_open_error;
            }

            // simple prevention from hooks to different devices, UNC is allowed
            if (std.mem.startsWith(u16, raw_path.slice(), &.{ '\\', '\\', '"' })) {
                continue :brk .file_open_error;
            }

            var status_block: win.IO_STATUS_BLOCK = undefined;
            const status_c = win.ntdll.NtOpenFile(
                &reader.handle,
                .{
                    .GENERIC = .{ .READ = true },
                    .STANDARD = .RIGHTS_ALL,
                    .SPECIFIC = .{ .FILE = .{ .READ_DATA = true } },
                },
                &.{ .ObjectName = &raw_path },
                &status_block,
                .VALID_FLAGS,
                .{
                    .IO = .SYNCHRONOUS_NONALERT,
                    .NON_DIRECTORY_FILE = true,
                    .OPEN_REPARSE_POINT = false,
                },
            );

            if (status_c != .SUCCESS)
                continue :brk .file_open_error;

            continue :brk .next_chunk;
        },
        .next_chunk => {
            const data = reader.read();
            if (data) |content| {
                const st = FileReader.writeSync(win.peb().ProcessParameters.hStdOutput, content);
                if (st != .SUCCESS) continue :brk .close_file;

                continue :brk .next_chunk;
            }
            continue :brk .close_file;
        },
        .close_file => {
            _ = win.ntdll.NtClose(reader.handle);
            reader.handle = undefined;
            reader.offset = 0;

            continue :brk .next_file;
        },
        .file_open_error => {
            print("\nerror: Failed to open file\n   ");
            return 1;
        },
    }

    if (iterator.overflow) {
        print("\nerror: Arguments too long\n   ");
        return 1;
    }

    return 0;
}

pub const FileReader = struct {
    handle: win.HANDLE,
    buffer: []u8,
    offset: win.LARGE_INTEGER = 0,

    pub inline fn read(this: *@This()) ?[]const u8 {
        const data = readSync(this.handle, this.buffer, this.offset);
        if (data) |d|
            this.offset += @bitCast(d.len);

        return data;
    }

    pub fn readSync(handle: win.HANDLE, buffer: []u8, offset: i64) ?[]const u8 {
        var status: win.IO_STATUS_BLOCK = undefined;
        const s = win.ntdll.NtReadFile(
            handle,
            null,
            null,
            null,
            &status,
            buffer.ptr,
            @intCast(buffer.len),
            &offset,
            null,
        );

        if (s != .SUCCESS)
            return null;

        if (status.u.Status == .END_OF_FILE) return null;
        return buffer[0..status.Information];
    }

    pub fn writeSync(handle: win.HANDLE, buffer: []const u8) win.NTSTATUS {
        var status: win.IO_STATUS_BLOCK = undefined;
        return win.ntdll.NtWriteFile(
            handle,
            null,
            null,
            null,
            &status,
            buffer.ptr,
            @intCast(buffer.len),
            null,
            null,
        );
    }
};

/// Debug only, we do not care if it fails and its not buffered
pub inline fn print(buffer: []const u8) void {
    _ = FileReader.writeSync(win.peb().ProcessParameters.hStdError, buffer);
}

/// The reason for this iterator is that i work with WTF16 anyway so i do not need to go back and forth with utf8
/// Windows command-line iterator following the post-2008 MSVC C runtime rules
/// (not `CommandLineToArgvW`). Yields WTF-16 LE arguments.
///
/// - https://learn.microsoft.com/en-us/cpp/cpp/main-function-command-line-args#parsing-c-command-line-arguments
/// - https://daviddeley.com/autohotkey/parameters/parameters.htm#WINCRULES
///
/// Unlike the C runtime, an empty command line yields no arguments at all.
pub const WindowsArgsIterator = struct {
    input: [:0]const u16,
    buffer: []u16,
    index: usize = 0,
    overflow: bool = false,

    pub fn next(self: *WindowsArgsIterator) ?[:0]const u16 {
        const in = self.input;
        const buf = self.buffer;
        var i = self.index;
        var len: usize = 0;
        var quotes = false;
        state: switch (enum { start, name, space, arg, overflow }.start) {
            .start => {
                if (buf.len == 0) continue :state .overflow;
                if (i != 0) continue :state .space;
                if (in[0] == 0) return null;
                continue :state .name;
            },
            .space => {
                while (in[i] == ' ' or in[i] == '\t') i += 1;
                if (in[i] == 0) return null;
                continue :state .arg;
            },
            .name => {
                if (in[i] == 0) break :state;
                defer i += 1;
                switch (in[i]) {
                    0 => break :state,
                    '"' => quotes = !quotes,
                    ' ', '\t' => break :state,
                    else => emit(buf, &len, in[i], 1) orelse continue :state .overflow,
                }
                continue :state .name;
            },
            .arg => {
                var j = i;
                while (in[j] == '\\') j += 1;
                const run = j - i;
                const c = in[j];

                if (c == '"') {
                    emit(buf, &len, '\\', @divTrunc(run, 2)) orelse continue :state .overflow;
                    i = j + 1;
                    if (run % 2 == 1) {
                        emit(buf, &len, '"', 1) orelse continue :state .overflow;
                    } else if (quotes and in[i] == '"') {
                        emit(buf, &len, '"', 1) orelse continue :state .overflow;
                        i += 1;
                    } else {
                        quotes = !quotes;
                    }
                    continue :state .arg;
                }

                emit(buf, &len, '\\', run) orelse continue :state .overflow;
                i = j;
                if (c == 0 or ((c == ' ' or c == '\t') and !quotes)) break :state;
                emit(buf, &len, c, 1) orelse continue :state .overflow;
                i += 1;
                continue :state .arg;
            },
            .overflow => {
                self.overflow = true;
                return null;
            },
        }

        buf[len] = 0;
        self.index = i;
        return buf[0..len :0];
    }

    inline fn emit(buf: []u16, len: *usize, c: u16, count: usize) ?void {
        if (count >= buf.len - len.*) return null;
        @memset(buf[len.*..][0..count], c);
        len.* += count;
        return {};
    }
};

extern "ntdll" fn RtlDosPathNameToNtPathName_U_WithStatus(
    DosFileName: [*:0]const u16,
    NtFileName: *win.UNICODE_STRING,
    FilePart: ?*?[*:0]u16,
    Reserved: ?*anyopaque,
) callconv(.winapi) win.NTSTATUS;
