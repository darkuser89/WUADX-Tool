#include "ArchiveBridge.h"
#include "zarchive/zarchivereader.h"
#include "zarchive/zarchivewriter.h"
#include <algorithm>
#include <cstring>
#include <cerrno>
#include <unistd.h>

// Swift owns the exclusive temporary file and decides whether to publish it.
struct WCWriter {
    int fd;
    int error = 0;
    // Aggregate the small compressed blocks and metadata into sequential writes.
    uint8_t buffer[1024 * 1024];
    size_t used = 0;
    ZArchiveWriter archive;

    explicit WCWriter(int descriptor) : fd(descriptor), archive(begin, output, this) {}
    static void begin(int32_t, void*) {}
    static void output(const void* bytes, size_t remaining, void* context) {
        auto& writer = *static_cast<WCWriter*>(context);
        auto src = static_cast<const uint8_t*>(bytes);
        while (remaining && !writer.error) {
            const size_t count = std::min(remaining, sizeof(writer.buffer) - writer.used);
            std::memcpy(writer.buffer + writer.used, src, count);
            writer.used += count;
            src += count;
            remaining -= count;
            if (writer.used == sizeof(writer.buffer)) writer.flush();
        }
    }

    void flush() {
        size_t done = 0;
        while (done < used && !error) {
            ssize_t n = write(fd, buffer + done, used - done);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { error = n == 0 ? EIO : errno; return; }
            done += n;
        }
        used = 0;
    }
};
struct WCReader {
    std::unique_ptr<ZArchiveReader> archive;
    ZArchiveNodeHandle current = ZARCHIVE_INVALID_NODE;
};

WCWriter* wcCreate(int fd) {
    try { return new WCWriter(fd); } catch (...) { return nullptr; }
}
void wcDestroy(WCWriter* w) { delete w; }
int wcError(WCWriter* w) { return w->error; }
bool wcBegin(WCWriter* w, const char* path, bool directory) {
    try { return directory ? w->archive.MakeDir(path) : w->archive.StartNewFile(path); }
    catch (...) { return false; }
}
bool wcAppend(WCWriter* w, const void* data, size_t count) {
    try { w->archive.AppendData(data, count); return !w->error; }
    catch (...) { return false; }
}
bool wcFinish(WCWriter* w) {
    try { w->archive.Finalize(); w->flush(); return !w->error; }
    catch (...) { return false; }
}
WCReader* wcOpen(const char* path) {
    try {
        auto reader = std::make_unique<WCReader>();
        reader->archive.reset(ZArchiveReader::OpenFromFile(path));
        return reader->archive ? reader.release() : nullptr;
    } catch (...) { return nullptr; }
}
void wcClose(WCReader* reader) { delete reader; }
bool wcLookup(WCReader* reader, const char* path, bool directory, uint64_t size) {
    try {
        auto& archive = *reader->archive;
        reader->current = archive.LookUp(path, !directory, directory);
        if (reader->current == ZARCHIVE_INVALID_NODE) return false;
        return directory ? archive.IsDirectory(reader->current) :
            archive.IsFile(reader->current) && archive.GetFileSize(reader->current) == size;
    } catch (...) { return false; }
}
bool wcRead(WCReader* reader, uint64_t offset, void* buffer, size_t length) {
    try { return reader->archive->ReadFromFile(reader->current, offset, length, buffer) == length; }
    catch (...) { return false; }
}

uint32_t wcCount(WCReader* reader, uint32_t parent) {
    return reader->archive->GetDirEntryCount(parent);
}
bool wcChild(WCReader* reader, uint32_t parent, uint32_t index, uint32_t* handle,
             char* name, size_t capacity, int64_t* length) {
    try {
        ZArchiveReader::DirEntry entry;
        if (!reader->archive->GetDirEntry(parent, index, entry) || entry.name.size() >= capacity ||
            entry.name.find('\0') != std::string_view::npos) return false;
        memcpy(name, entry.name.data(), entry.name.size());
        name[entry.name.size()] = 0;
        *length = entry.isDirectory ? -1 : static_cast<int64_t>(entry.size);
        *handle = entry.handle;
        return true;
    } catch (...) { return false; }
}
bool wcSelect(WCReader* reader, uint32_t handle) {
    if (!reader->archive->IsFile(handle)) return false;
    reader->current = handle;
    return true;
}
