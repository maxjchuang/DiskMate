#include "Measure.h"
#include <sys/vnode.h>
#include <sys/attr.h>
#include <sys/stat.h>
#include <unistd.h>
#include <fcntl.h>
#include <cstring>
#include <cstdint>
#include <cerrno>
#include <cstdlib>
#include <unordered_map>
#include <string>

#pragma pack(push,4)
struct Meta {
    uint32_t length;
    attribute_set_t returned;
    attrreference_t name;
    fsobj_type_t type;
    uint64_t inode;
};
#pragma pack(pop)

struct Link {
    uint32_t left;
    int64_t exclusive;
};
struct Tree {
    int64_t bytes=0, exclusive=0, unknown=0, errors=0;
    std::unordered_map<uint64_t,Link> links;
    std::string largest;
    int64_t largestBytes=0;
};

template<class T> static T next(const char *&pos) {
    T value;
    memcpy(&value,pos,sizeof(value));
    pos+=sizeof(value);
    return value;
}

static void walkBlocks(int fd,dev_t device,Tree &tree,int level) {
    struct attrlist attrs={};
    attrs.bitmapcount=ATTR_BIT_MAP_COUNT;
    attrs.commonattr=ATTR_BULK_REQUIRED | ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID;
    attrs.fileattr=ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE;
    attrs.forkattr=ATTR_CMNEXT_PRIVATESIZE;
    if(level>256){tree.errors++;return;}
    auto *buf=static_cast<char *>(malloc(65536));
    if (!buf) {tree.errors++;return;}
    int count;
    while((count=getattrlistbulk(fd,&attrs,buf,65536,FSOPT_ATTR_CMN_EXTENDED))>0) {
        const char *p=buf;
        for(int i=0;i<count;i++) {
            const Meta *m=reinterpret_cast<const Meta *>(p);
            if (m->length<sizeof(Meta) || m->length>(size_t)(buf+65536-p) ||
                (m->returned.commonattr & attrs.commonattr)!=attrs.commonattr) {
                tree.errors++;
                free(buf);
                return;
            }
            p+=m->length;
            // The fork attribute follows file attributes in each packed record.
            const char *name=reinterpret_cast<const char *>(&m->name)+m->name.attr_dataoffset;
            if(m->type==VDIR) {
                int child=openat(fd,name,O_DIRECTORY|O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
                struct stat st;
                if (child<0 || fstat(child,&st) || st.st_dev!=device) tree.errors++;
                else {
                    int64_t before=tree.bytes;
                    walkBlocks(child,device,tree,level+1);
                    if(level==0 && tree.bytes-before>tree.largestBytes) {
                        tree.largestBytes=tree.bytes-before;
                        tree.largest=name;
                    }
                }
                if(child>=0) close(child);
                continue;
            }
            if(m->type!=VREG && m->type!=VLNK)continue;
            const char *pos=reinterpret_cast<const char *>(m)+sizeof(Meta);
            const bool known=m->returned.forkattr & ATTR_CMNEXT_PRIVATESIZE;
            if((m->returned.fileattr & attrs.fileattr)!=attrs.fileattr || p-pos<(known?20:12)) {
                tree.errors++;
                continue;
            }
            uint32_t nlink=next<uint32_t>(pos);
            int64_t allocated=next<int64_t>(pos);
            int64_t priv=known ? next<int64_t>(pos):0;
            if(allocated<0 || nlink==0) {tree.errors++;continue;}
            if (!known || priv<0 || priv>allocated) {
                if(allocated)tree.unknown++;
                priv=0;
            }
            // Only count private blocks once, and only if every link is
            // inside this worktree. Never follow symlinks to another project.
            if(nlink>1) {
                const uint64_t inode=m->inode;
                auto entry=tree.links.emplace(inode,Link{nlink,priv});
                if(entry.first->second.left>0 && --entry.first->second.left==0)
                    tree.exclusive+=entry.first->second.exclusive;
                if(!entry.second)continue;
            } else tree.exclusive+=priv;
            tree.bytes+=allocated;
        }
    }
    if(count<0)tree.errors++;
    free(buf);
}

CheckoutSize checkoutSize(const char *path, char *name, int capacity) {
    Tree tree;
    int fd=open(path,O_DIRECTORY|O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
    struct stat st;
    if(fd<0 || fstat(fd,&st)) tree.errors++;
    else walkBlocks(fd,st.st_dev,tree,0);
    if(fd>=0) close(fd);
    if(capacity>0) strlcpy(name,tree.largest.c_str(),capacity);
    return {tree.bytes,tree.exclusive,tree.unknown,tree.errors,tree.largestBytes};
}
