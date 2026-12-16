#include "Measure.h"
#include <sys/attr.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdlib.h>
#include <stddef.h>
#include <string.h>
#include <errno.h>
#include <stdio.h>
#include <stdatomic.h>
#include <limits.h>

struct ScanToken { atomic_int cancelled; };
ScanToken *newScanToken(void) { return calloc(1,sizeof(ScanToken)); }
void stopScan(ScanToken *token) { atomic_store(&token->cancelled,1); }
void freeScanToken(ScanToken *token) { free(token); }
typedef struct {
    ScanToken *token;
    LargeEntry callback;
    void *context;
    int64_t minimum;
    int errors;
    const char *excluded;
    char path[PATH_MAX];
} Browser;

static int extend(Browser *b,size_t length,const char *name) {
    size_t n=strlen(name);
    size_t slash=length>1;
    if (length+slash+n>=PATH_MAX) { b->errors++; return 0; }
    if (slash) b->path[length]='/';
    memcpy(b->path+length+slash,name,n+1);
    return 1;
}

// APFS returns variable-length records, with fields aligned to four bytes.
#pragma pack(push,4)
typedef struct {
    uint32_t length;
    attribute_set_t fields;
    attrreference_t name;
    fsobj_type_t type;
    union {
        off_t allocated;
        struct { struct timespec modified; off_t allocated; } dated;
    };
} Entry;
#pragma pack(pop)

static int project(const char *name, int mode) {
    if (mode==InspectDependency) {
        const char *ext=strrchr(name,'.');
        if (!strcasecmp(name,".npmrc") || !strncasecmp(name,".env.",5) ||
            !strcasecmp(name,".gitmodules") || !strcasecmp(name,".aws") ||
            (ext && (!strcasecmp(ext,".key") || !strcasecmp(ext,".p12") ||
                     !strcasecmp(ext,".keychain-db") || !strcasecmp(ext,".app")))) return 1;
    }
    if (mode==InspectWorkspace || mode==InspectDependency) {
        return !strcasecmp(name,".git") || !strcasecmp(name,".hg") || !strcasecmp(name,".svn") ||
               !strcasecmp(name,".codex") || !strcasecmp(name,".ssh") || !strcasecmp(name,".gnupg") ||
               !strcasecmp(name,".env") || !strcasecmp(name,".jj");
    }
    if (mode==3 && (!strcasecmp(name,".vscode") || !strcasecmp(name,"CMakeLists.txt") ||
                    !strcasecmp(name,"Cargo.toml") || !strcasecmp(name,"Package.swift") ||
                    !strcasecmp(name,".gitignore"))) return 0;
    if (mode==5) {
        static const char *private[] = {
            "src", "node_modules", ".gitconfig", "credentials", ".aws", "chat",
            "chats", "sessions", "conversations", "history.jsonl", "keychains",
            "backups", "messages", "wallet", "id_rsa", ".env.local", "Gemfile",
            "Projects", "repos", "Documents", "Desktop", "Downloads", "Movies", "Pictures",
            "Music", "CloudStorage", "iCloud", "OneDrive", "Dropbox", "LarkShell", "Claude",
            "Codex", "ChatGPT", "WeChat", "Doubao", "Cursor", "Trae", "ChatHistory",
            "build.gradle", "pom.xml", "composer.json", "requirements.txt", NULL
        };
        for (int i=0; private[i]; i++) if (!strcasecmp(name,private[i])) return 1;
        const char *suffix=strrchr(name,'.');
        static const char *extra[] = {".dSYM",".xcworkspace",".bundle",".framework",".kdbx",
            ".pem",".key",".gpg",".ovpn",".db",".sqlite3",".doc",".xls",".pptx",".numbers",
            ".java",".rs",".r",".lua",".scala",".zsh",".bash",".fish",".cc",".hpp",".mm",
            ".svelte",".css",".scss",".csproj",".sln",".vue",".gradle",".mod",".mjs",".cjs",
            ".lock",".dart",".ps1",".tf",".txt",".rtf",".csv",".ods",".odt",".pfx",".keychain",".git",".swiftpm",".xcodeproj",".bak",".backup",NULL};
        for (int i=0; suffix && extra[i];i++) if (!strcasecmp(suffix,extra[i])) return 1;
    }
    int strict=mode==2 || mode==5;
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
    if ((strict || mode==4) && mode!=5 && ext && !strcasecmp(ext,".zip")) return 1;
    if (strict || mode==4) {
        if (!strcasecmp(name,"package.json") || !strcasecmp(name,"go.mod") ||
            !strcasecmp(name,"pyproject.toml") || !strcasecmp(name,"Makefile")) return 1;
        static const char *source[] = {".ts",".tsx",".js",".jsx",".swift",".py",".go",".c",".cpp",".h",".m",".rs",".rb",".java",".sh",".vue",".kt",".cs",".dart",".php",".html",".sql",".md",".jsonl",".sqlite",".jsx",".kts",".ipynb",".pl",".yaml",".toml",".pem",".p12",".docx",".pdf",".pages",".xlsx",NULL};
        for (int i=0; ext && source[i]; i++) if (!strcasecmp(ext,source[i])) return 1;
    }
    return 0;
}

static void walk(int fd, dev_t device, int inspect, Measurement *result, int depth, Browser *browser, ScanToken *review) {
    if (review && scanStopped(review)) { result->incomplete=1; return; }
    size_t length=browser ? strlen(browser->path) : 0;
    struct attrlist attrs = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_BULK_REQUIRED | ATTR_CMN_OBJTYPE,
        .fileattr = ATTR_FILE_ALLOCSIZE
    };
    int dated=browser || inspect==InspectWorkspace || inspect==InspectDependency;
    if (dated) attrs.commonattr|=ATTR_CMN_MODTIME;
    char *buffer = malloc(65536);
    if (!buffer || depth>180) { result->incomplete=1; free(buffer); return; }
    int count;
    while ((count=getattrlistbulk(fd,&attrs,buffer,65536,0)) > 0) {
        if (browser && atomic_load(&browser->token->cancelled)) { free(buffer); return; }
        char *p=buffer;
        for (int i=0;i<count;i++) {
            if (review && scanStopped(review)) {result->incomplete=1;free(buffer);return;}
            Entry *entry=(Entry *)p;
            size_t minimum=offsetof(Entry,allocated)+(dated ? sizeof(struct timespec):0);
            if (entry->fields.fileattr & ATTR_FILE_ALLOCSIZE) minimum+=sizeof(off_t);
            if (entry->length<minimum || entry->length>(size_t)(buffer+65536-p) ||
                (entry->fields.commonattr & attrs.commonattr)!=attrs.commonattr) {
                result->incomplete=1; free(buffer); return;
            }
            p+=entry->length;
            if (dated && entry->dated.modified.tv_sec>result->latestWrite)
                result->latestWrite=entry->dated.modified.tv_sec;
            const char *name=(char *)&entry->name + entry->name.attr_dataoffset;
            int guarded=inspect && project(name,review ? 5:inspect);
            if (guarded) result->protectedTree=1;
            if (entry->type==VDIR) {
                if (browser) {
                    if (atomic_load(&browser->token->cancelled)) { free(buffer); return; }
                    if (!extend(browser,length,name)) { result->incomplete=1; continue; }
                    // A system firmlink may share st_dev with the data volume.
                    // Enter the user home only through the independent home jobs.
                    if ((browser->excluded && !strcmp(browser->excluded,browser->path)) ||
                        !strcmp(browser->path,"/System/Volumes")) {
                        result->incomplete=1;
                        browser->path[length]=0;
                        continue;
                    }
                }
                int child=openat(fd,name,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
                struct stat st;
                if (child<0 || fstat(child,&st)) {
                    result->incomplete=1;
                    if (browser) browser->errors++;
                } else if (device==st.st_dev) {
                    Measurement sub={0};
                    walk(child,device,inspect,&sub,depth+1,browser,review);
                    result->bytes+=sub.bytes;
                    result->files+=sub.files;
                    if (sub.latestWrite>result->latestWrite) result->latestWrite=sub.latestWrite;
                    result->protectedTree|=sub.protectedTree;
                    result->incomplete|=sub.incomplete;
                    if (browser && sub.bytes>=browser->minimum && !atomic_load(&browser->token->cancelled))
                        browser->callback(browser->context,browser->path,sub.bytes,1,sub.incomplete,guarded||sub.protectedTree,sub.latestWrite);
                } else result->incomplete=1;
                if (child>=0) close(child);
                if (browser) browser->path[length]=0;
            } else if (entry->type==VREG || entry->type==VLNK) {
                if (entry->type==VLNK && (inspect==2 || inspect==5)) result->protectedTree=1;
                if (entry->fields.fileattr & ATTR_FILE_ALLOCSIZE) result->bytes+=(dated ? entry->dated.allocated : entry->allocated);
                else result->incomplete=1;
                if (browser && entry->type==VREG && (entry->fields.fileattr & ATTR_FILE_ALLOCSIZE) &&
                    entry->dated.allocated>=browser->minimum && extend(browser,length,name)) {
                    browser->callback(browser->context,browser->path,entry->dated.allocated,0,0,guarded,entry->dated.modified.tv_sec);
                    browser->path[length]=0;
                }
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
        else { walk(fd,st.st_dev,inspect,&result,0,NULL,NULL); close(fd); }
    } else result.incomplete=1;
    return result;
}

// Distinct from cleanup verification. Cancellation never produces a complete size.
Measurement reviewDirectory(const char *path, ScanToken *token) {
    Measurement result={0};
    int fd=open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    struct stat st;
    if(fd<0 || fstat(fd,&st)) result.incomplete=1;
    else walk(fd,st.st_dev,InspectWorkspace,&result,0,NULL,token);
    if(fd>=0) close(fd);
    if(scanStopped(token)) result.incomplete=1;
    return result;
}

// APFS exposes container free space through statfs, and per-volume usage here.
int64_t volumeUsage(const char *path) {
    struct attrlist attrs = { .bitmapcount=ATTR_BIT_MAP_COUNT, .volattr=ATTR_VOL_INFO|ATTR_VOL_SPACEUSED };
    struct __attribute__((packed,aligned(4))) { uint32_t length; off_t bytes; } result={0};
    if (getattrlist(path,&attrs,&result,sizeof(result),0) || result.length!=sizeof(result)) return -1;
    return result.bytes;
}

int scanLarge(const char *root, const char *excluded, int inspect, int64_t minimum, ScanToken *token, void *context, LargeEntry callback) {
    Browser b={.token=token,.callback=callback,.context=context,.minimum=minimum,.excluded=excluded};
    if (strlcpy(b.path,root,PATH_MAX)>=PATH_MAX) return 1;
    struct stat st;
    if (lstat(root,&st)) return 1;
    if (S_ISLNK(st.st_mode)) return 0;
    const char *name=strrchr(root,'/');
    int guarded=project(name ? name+1 : root,5);
    if (S_ISREG(st.st_mode)) {
        if (st.st_blocks*512>=minimum) callback(context,root,st.st_blocks*512,0,0,guarded,st.st_mtimespec.tv_sec);
        return 0;
    }
    if (!S_ISDIR(st.st_mode)) return 0;
    int fd=open(root,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
    if (fd<0) return 1;
    Measurement result={0};
    walk(fd,st.st_dev,inspect,&result,0,&b,NULL);
    close(fd);
    if (!atomic_load(&token->cancelled) && result.bytes>=minimum && !excluded && strcmp(root,"/"))
        callback(context,root,result.bytes,1,result.incomplete,guarded || result.protectedTree,result.latestWrite);
    return b.errors + (result.incomplete && !b.errors);
}
int privateEntryName(const char *name) { return project(name,5); }

int scanStopped(ScanToken *token) { return atomic_load(&token->cancelled); }

// A negative value means the file system cannot report the private allocation.
int64_t privateFileBytes(const char *path) {
    struct attrlist fields={.bitmapcount=ATTR_BIT_MAP_COUNT,.forkattr=ATTR_CMNEXT_PRIVATESIZE};
    struct __attribute__((packed,aligned(4))) {uint32_t length; int64_t bytes;} result={0};
    if (getattrlist(path,&fields,&result,sizeof(result),FSOPT_ATTR_CMN_EXTENDED|FSOPT_NOFOLLOW)
        || result.length!=sizeof(result)) return -1;
    return result.bytes;
}

// Only metadata from processes owned by the current user. Never collect argv.
#include <libproc.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <mach/mach_time.h>
uint64_t monitorClock(void) { return mach_absolute_time(); }
int64_t activeSwap(void) {
    struct xsw_usage usage = {0};
    size_t len=sizeof(usage);
    return sysctlbyname("vm.swapusage",&usage,&len,NULL,0)==0 ? (int64_t)usage.xsu_used:-1;
}
int collectProcesses(void *context, ProcessSample callback) {
    int n=proc_listpids(PROC_UID_ONLY,getuid(),NULL,0);
    if (n<=0 || n>16000000) return -1;
    int size=n+4096, skipped=0;
    pid_t *pids=malloc(size);
    if (!pids) return -1;
    n=proc_listpids(PROC_UID_ONLY,getuid(),pids,size);
    if (n<=0 || n>=size) { free(pids); return -1; }
    for (int i=0;i<n/(int)sizeof(pid_t);i++) {
        int pid=pids[i];
        struct rusage_info_v2 r={0};
        char path[PROC_PIDPATHINFO_MAXSIZE]={0};
        if (pid<=0 || proc_pid_rusage(pid,RUSAGE_INFO_V2,(rusage_info_t *)&r)!=0 ||
            r.ri_proc_start_abstime==0 || proc_pidpath(pid,path,sizeof(path))<=0) {
            skipped++;
            continue;
        }
        callback(context,pid,r.ri_proc_start_abstime,path,r.ri_phys_footprint,r.ri_diskio_byteswritten);
    }
    free(pids);
    return skipped;
}
