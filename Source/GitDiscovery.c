#include "Measure.h"
#include <errno.h>
#include <fts.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <unistd.h>
#include <sys/attr.h>
#include <sys/fsgetpath.h>
#include <sys/mount.h>

// Each linked checkout has an entry in <common git dir>/worktrees. Search
// for the registry, including hidden and bare repositories, on each volume.
static int catalogSearch(const char *volume, ScanToken *token, void *context, RegistryHit hit) {
    struct statfs fs;
    if (statfs(volume,&fs)) return -1;
    struct {
        uint32_t size;
        attrreference_t ref;
        char name[12];
    } pattern={0};
    pattern.size=sizeof(pattern);
    pattern.ref.attr_dataoffset=sizeof(attrreference_t);
    pattern.ref.attr_length=sizeof("worktrees");
    memcpy(pattern.name,"worktrees",sizeof("worktrees"));
    struct attrlist fields={.bitmapcount=ATTR_BIT_MAP_COUNT,.commonattr=ATTR_CMN_FILEID};
    char buffer[16384];
    struct fssearchblock block={
        .returnattrs=&fields,.returnbuffer=buffer,.returnbuffersize=sizeof(buffer),
        .maxmatches=512,.timelimit={0,200000},
        .searchparams1=&pattern,.sizeofsearchparams1=sizeof(pattern),
        .searchparams2=&pattern,.sizeofsearchparams2=sizeof(pattern),
        .searchattrs={.bitmapcount=ATTR_BIT_MAP_COUNT,.commonattr=ATTR_CMN_NAME}
    };
    struct searchstate state={0};
    unsigned int options=SRCHFS_START|SRCHFS_MATCHDIRS;
    int missed=0;
    while (!scanStopped(token)) {
        unsigned long count=0;
        int status=searchfs(volume,&block,&count,0x08000103,options,&state);
        int failure=errno;
        if (status!=0 && failure!=EAGAIN && failure!=EINTR) return -1;
        options=SRCHFS_MATCHDIRS;
        size_t offset=0;
        for (unsigned long i=0;i<count;i++) {
            uint32_t length;
            uint64_t file;
            if (offset+sizeof(length)+sizeof(file)>sizeof(buffer)) return -1;
            memcpy(&length,buffer+offset,sizeof(length));
            if (length<sizeof(length)+sizeof(file) || length>sizeof(buffer)-offset) return -1;
            memcpy(&file,buffer+offset+sizeof(length),sizeof(file));
            offset+=length;
            char path[PATH_MAX];
            if (fsgetpath(path,sizeof(path),&fs.f_fsid,file)>0) hit(context,path);
            else missed++;
        }
        if (status==0) return missed;
    }
    return missed;
}

int searchGitRegistries(const char *volume, ScanToken *token, void *context, RegistryHit hit) {
    int result=catalogSearch(volume,token,context,hit);
    if (result>=0 || scanStopped(token)) return result;
    // Not every local filesystem implements searchfs. Do not cross mounts
    // or follow directory links when walking those volumes.
    char *roots[]={strdup(volume),NULL};
    if (!roots[0]) return -1;
    FTS *stream=fts_open(roots,FTS_PHYSICAL|FTS_XDEV|FTS_NOCHDIR|FTS_NOSTAT,NULL);
    int missed=0;
    if (stream) {
        while (!scanStopped(token)) {
            errno=0;
            FTSENT *entry=fts_read(stream);
            if (!entry) { if (errno) missed++; break; }
            if (entry->fts_info==FTS_ERR || entry->fts_info==FTS_DNR) missed++;
            if (entry->fts_info==FTS_D && !strcmp(entry->fts_name,"worktrees")) hit(context,entry->fts_path);
        }
        fts_close(stream);
    } else missed=-1;
    free(roots[0]);
    return missed;
}
