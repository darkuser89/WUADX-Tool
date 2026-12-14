#ifndef WC_ARCHIVE_BRIDGE_H
#define WC_ARCHIVE_BRIDGE_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct WCWriter WCWriter;
typedef struct WCReader WCReader;
WCWriter* wcCreate(int fd);
void wcDestroy(WCWriter* w);
bool wcBegin(WCWriter* w, const char* path, bool directory);
bool wcAppend(WCWriter* w, const void* data, size_t count);
bool wcFinish(WCWriter* w);
int wcError(WCWriter* w);
WCReader* wcOpen(const char* path);
void wcClose(WCReader* reader);
uint32_t wcCount(WCReader* reader, uint32_t parent);
bool wcChild(WCReader* reader, uint32_t parent, uint32_t index, uint32_t* handle,
             char* name, size_t capacity, int64_t* length);
bool wcSelect(WCReader* reader, uint32_t handle);
bool wcLookup(WCReader* reader, const char* path, bool directory, uint64_t size);
bool wcRead(WCReader* reader, uint64_t offset, void* buffer, size_t length);
#ifdef __cplusplus
}
#endif

#endif
