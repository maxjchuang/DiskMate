#include <stdint.h>
typedef struct {
    int64_t bytes;
    int64_t files;
    int protectedTree;
    int incomplete;
} Measurement;
Measurement measureTree(const char *path, int inspect);
int64_t volumeUsage(const char *path);
