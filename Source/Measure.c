#include "Measure.h"
#include <sys/attr.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <stdio.h>

// APFS returns variable-length records, with fields aligned to four bytes.
#pragma pack(push,4)
typedef struct {
    uint32_t length;
    attribute_set_t fields;
    attrreference_t name;
    fsobj_type_t type;
    off_t allocated;
} Entry;
#pragma pack(pop)

static int project(const char *name, int mode) {
    if (mode==3 && (!strcasecmp(name,".vscode") || !strcasecmp(name,"CMakeLists.txt") ||
                    !strcasecmp(name,"Cargo.toml") || !strcasecmp(name,"Package.swift") ||
                    !strcasecmp(name,".gitignore"))) return 0;
    int strict=mode==2;
    static const char *markers[] = {
        ".git", ".hg", ".svn", ".jj", ".bzr", ".gitmodules", ".gitignore",
        ".idea", ".vscode", ".ssh", ".gnupg", ".claude", ".codex", ".env",
        "CMakeLists.txt", "Package.swift", "Cargo.toml", "go.work", NULL
    };
    for (int i=0; markers[i]; i++) {
        if (!strcasecmp(name,markers[i])) return 1;
    }
    const char *ext = strrchr(name,'.');
    if (ext && (!strcasecmp(ext,".app") || !strcasecmp(ext,".xcodeproj") ||
                !strcasecmp(ext,".photoslibrary") || !strcasecmp(ext,".keychain-db"))) return 1;
    if (strict || mode==4) {
        if (!strcasecmp(name,"package.json") || !strcasecmp(name,"go.mod") ||
            !strcasecmp(name,"pyproject.toml") || !strcasecmp(name,"Makefile")) return 1;
        static const char *source[] = {".ts",".tsx",".js",".jsx",".swift",".py",".go",".c",".cpp",".h",".m",".rs",".rb",".java",".sh",".vue",".kt",".cs",".dart",".php",".html",".sql",".md",".jsonl",".sqlite",".jsx",".kts",".ipynb",".pl",".yaml",".toml",".pem",".p12",".docx",".pdf",".pages",".xlsx",".zip",NULL};
        for (int i=0; ext && source[i]; i++) if (!strcasecmp(ext,source[i])) return 1;
    }
    return 0;
}

static void walk(int fd, dev_t device, int inspect, Measurement *result, int depth) {
    struct attrlist attrs = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_BULK_REQUIRED | ATTR_CMN_OBJTYPE,
        .fileattr = ATTR_FILE_ALLOCSIZE
    };
    char *buffer = malloc(65536);
    if (!buffer || depth>180) { result->incomplete=1; free(buffer); return; }
    int count;
    while ((count=getattrlistbulk(fd,&attrs,buffer,65536,0)) > 0) {
        char *p=buffer;
        for (int i=0;i<count;i++) {
            Entry *entry=(Entry *)p;
            if (entry->length<sizeof(Entry)-8 || p+entry->length>buffer+65536 ||
                (entry->fields.commonattr & attrs.commonattr)!=attrs.commonattr) {
                result->incomplete=1; free(buffer); return;
            }
            p+=entry->length;
            const char *name=(char *)&entry->name + entry->name.attr_dataoffset;
            if (inspect && project(name,inspect)) result->protectedTree=1;
            if (entry->type==VDIR) {
                int child=openat(fd,name,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
                if (child<0) { result->incomplete=1; continue; }
                struct stat st;
                if (fstat(child,&st) || device!=st.st_dev) result->incomplete=1;
                else walk(child,device,inspect,result,depth+1);
                close(child);
            } else if (entry->type==VREG || entry->type==VLNK) {
                if (entry->type==VLNK && inspect==2) result->protectedTree=1;
                if (entry->fields.fileattr & ATTR_FILE_ALLOCSIZE) result->bytes+=entry->allocated;
                else result->incomplete=1;
                result->files++;
            } else if (inspect) result->protectedTree=1;
        }
    }
    if (count<0) result->incomplete=1;
    free(buffer);
}

Measurement measureTree(const char *path, int inspect) {
    Measurement result={0};
    struct stat st;
    if (lstat(path,&st)) { result.incomplete=errno!=ENOENT; return result; }
    if (S_ISREG(st.st_mode)) {
        result.bytes=st.st_blocks*512;
        result.files=1;
    } else if (S_ISDIR(st.st_mode)) {
        int fd=open(path,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
        if (fd<0) result.incomplete=1;
        else { walk(fd,st.st_dev,inspect,&result,0); close(fd); }
    } else result.incomplete=1;
    return result;
}

// APFS exposes container free space through statfs, and per-volume usage here.
int64_t volumeUsage(const char *path) {
    struct attrlist attrs = { .bitmapcount=ATTR_BIT_MAP_COUNT, .volattr=ATTR_VOL_INFO|ATTR_VOL_SPACEUSED };
    struct __attribute__((packed,aligned(4))) { uint32_t length; off_t bytes; } result={0};
    if (getattrlist(path,&attrs,&result,sizeof(result),0) || result.length!=sizeof(result)) return -1;
    return result.bytes;
}
