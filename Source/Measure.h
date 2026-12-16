#include <stdint.h>
typedef struct {
    int64_t bytes;
    int64_t files;
    int64_t latestWrite;
    int protectedTree;
    int incomplete;
} Measurement;
Measurement measureTree(const char *path, int inspect);
int64_t volumeUsage(const char *path);

typedef void (*LargeEntry)(void *context, const char *path, int64_t bytes, int directory, int partial, int guarded, int64_t latest);
typedef struct ScanToken ScanToken;
ScanToken *newScanToken(void);
void stopScan(ScanToken *token);
void freeScanToken(ScanToken *token);
int scanLarge(const char *root, const char *excluded, int inspect, int64_t minimum, ScanToken *token, void *context, LargeEntry callback);
int privateEntryName(const char *name);

// Workspaces may contain scripts. Only guard embedded repositories and protected data here.
enum { InspectWorkspace = 6, InspectDependency = 7 };

typedef void (*RegistryHit)(void *context, const char *path);
int scanStopped(ScanToken *token);
typedef Measurement ReviewStats;
Measurement reviewDirectory(const char *path, ScanToken *token);
int searchGitRegistries(const char *volume, ScanToken *token, void *context, RegistryHit hit);

typedef struct {
    int64_t bytes;
    int64_t exclusive;
    int64_t unknown;
    int64_t errors;
    int64_t largestBytes;
} CheckoutSize;
#ifdef __cplusplus
extern "C"
#endif
CheckoutSize checkoutSize(const char *path, char *name, int capacity);
int64_t privateFileBytes(const char *path);

typedef void (*ProcessSample)(void *, int32_t, uint64_t, const char *, int64_t, int64_t);
int collectProcesses(void *context, ProcessSample callback);
int64_t activeSwap(void);
uint64_t monitorClock(void);
