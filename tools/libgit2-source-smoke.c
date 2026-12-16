#include <git2.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#define CHECK(x) do { int e=(x); if(e<0) { const git_error *err=git_error_last(); fprintf(stderr,"FAIL %s: %d %s\n",#x,e,err?err->message:""); return 1; } } while(0)
#define ASSERT(x) do { if(!(x)) { fprintf(stderr,"FAIL assertion %s\n",#x); return 1; } } while(0)
static void oid_line(const char *name,const git_oid *id) { char hex[GIT_OID_HEXSZ+1]; git_oid_tostr(hex,sizeof(hex),id); printf("%s=%s\n",name,hex); }
int main(int argc,char **argv) {
    git_repository *r=NULL,*cloned=NULL; git_index *idx=NULL; git_signature *sig=NULL;
    git_tree *tree=NULL,*oldtree=NULL; git_commit *first=NULL,*second=NULL; git_blob *blob=NULL;
    git_diff *diff=NULL; git_buf patch=GIT_BUF_INIT; git_object *obj=NULL;
    git_oid b1,t1,c1,b2,t2,c2,tag; git_reference *ref=NULL;
    int major,minor,rev;
    CHECK(git_libgit2_init());
    const char *ca=getenv("LIBGIT2_SOURCE_TEST_CA");
    if(ca) CHECK(git_libgit2_opts(GIT_OPT_SET_SSL_CERT_LOCATIONS,ca,NULL));
    git_libgit2_version(&major,&minor,&rev);
    printf("version=%d.%d.%d\n",major,minor,rev);
    ASSERT(major==1 && minor==9 && rev==7);
    ASSERT((git_libgit2_features() & (GIT_FEATURE_HTTPS|GIT_FEATURE_SSH)) == (GIT_FEATURE_HTTPS|GIT_FEATURE_SSH));
    if(argc==5 && strcmp(argv[1],"clone")==0) {
        git_clone_options opts=GIT_CLONE_OPTIONS_INIT;
        opts.fetch_opts.proxy_opts.type=GIT_PROXY_NONE;
        int result=git_clone(&r,argv[2],argv[3],&opts);
        if(strcmp(argv[4],"ok")==0) { CHECK(result); ASSERT(!git_repository_head_unborn(r)); printf("clone=PASS\n"); }
        else { ASSERT(result<0); const git_error *err=git_error_last(); ASSERT(err); printf("negative_error=%d:%s\n",result,err->message); if(strcmp(argv[4],"cert")==0) ASSERT(result==GIT_ECERTIFICATE); printf("negative=PASS\n"); }
        git_repository_free(r); git_libgit2_shutdown(); return 0;
    }
    if(argc!=2) { fprintf(stderr,"usage: smoke WORK | clone URL DEST ok|cert|fail\n"); return 2; }
    char path[4096],file[4096],clonepath[4096];
    snprintf(path,sizeof(path),"%s/repo",argv[1]); snprintf(file,sizeof(file),"%s/data.txt",path); snprintf(clonepath,sizeof(clonepath),"%s/clone",argv[1]);
    CHECK(git_repository_init(&r,path,0));
    ASSERT(git_repository_head(&ref,r)==GIT_EUNBORNBRANCH);
    CHECK(git_signature_new(&sig,"Source Closure","source@example.invalid",1700000000,0));
    const char *one="libgit2 source closure\nfirst line\n";
    FILE *f=fopen(file,"wb"); ASSERT(f); ASSERT(fwrite(one,1,strlen(one),f)==strlen(one)); fclose(f);
    CHECK(git_blob_create_from_buffer(&b1,r,one,strlen(one)));
    CHECK(git_blob_lookup(&blob,r,&b1)); ASSERT(git_blob_rawsize(blob)==strlen(one)); ASSERT(memcmp(git_blob_rawcontent(blob),one,strlen(one))==0); git_blob_free(blob); blob=NULL;
    CHECK(git_repository_index(&idx,r)); CHECK(git_index_add_bypath(idx,"data.txt")); CHECK(git_index_write(idx)); CHECK(git_index_write_tree(&t1,idx));
    CHECK(git_tree_lookup(&tree,r,&t1)); CHECK(git_commit_create(&c1,r,"HEAD",sig,sig,NULL,"initial source commit",tree,0,NULL));
    git_tree_free(tree); tree=NULL; CHECK(git_commit_lookup(&first,r,&c1));
    const char *two="libgit2 source closure\nsecond line\nthird line\n";
    f=fopen(file,"wb"); ASSERT(f); fwrite(two,1,strlen(two),f); fclose(f);
    CHECK(git_blob_create_from_buffer(&b2,r,two,strlen(two))); CHECK(git_index_add_bypath(idx,"data.txt")); CHECK(git_index_write(idx)); CHECK(git_index_write_tree(&t2,idx));
    CHECK(git_tree_lookup(&tree,r,&t2)); CHECK(git_commit_create_v(&c2,r,"HEAD",sig,sig,NULL,"updated source commit",tree,1,first));
    CHECK(git_commit_lookup(&second,r,&c2)); ASSERT(git_commit_parentcount(second)==1); ASSERT(git_oid_equal(git_commit_parent_id(second,0),&c1));
    CHECK(git_commit_tree(&oldtree,first)); CHECK(git_diff_tree_to_tree(&diff,r,oldtree,tree,NULL)); ASSERT(git_diff_num_deltas(diff)==1); CHECK(git_diff_to_buf(&patch,diff,GIT_DIFF_FORMAT_PATCH)); ASSERT(strstr(patch.ptr,"+second line"));
    CHECK(git_tag_create(&tag,r,"closure-v1",(git_object*)second,sig,"source closure",0));
    CHECK(git_clone(&cloned,path,clonepath,NULL)); CHECK(git_revparse_single(&obj,cloned,"HEAD:data.txt")); ASSERT(git_object_type(obj)==GIT_OBJECT_BLOB); ASSERT(git_oid_equal(git_object_id(obj),&b2)); git_object_free(obj); obj=NULL;
    ASSERT(git_revparse_single(&obj,r,"refs/heads/does-not-exist")==GIT_ENOTFOUND);
    git_oid missing; CHECK(git_oid_fromstr(&missing,"1111111111111111111111111111111111111111")); ASSERT(git_blob_lookup(&blob,r,&missing)==GIT_ENOTFOUND);
    git_oid invalid; ASSERT(git_oid_fromstr(&invalid,"not-an-object-id")<0);
    git_repository *absent=NULL; snprintf(file,sizeof(file),"%s/does-not-exist",argv[1]); ASSERT(git_repository_open(&absent,file)==GIT_ENOTFOUND);
    oid_line("blob1",&b1); oid_line("blob2",&b2); oid_line("tree1",&t1); oid_line("tree2",&t2); oid_line("commit1",&c1); oid_line("commit2",&c2); oid_line("tag",&tag);
    printf("repo_write_read_object_tree_commit_diff_tag_clone_negative=PASS\n");
    git_buf_dispose(&patch); git_diff_free(diff); git_tree_free(oldtree); git_tree_free(tree); git_commit_free(second); git_commit_free(first); git_signature_free(sig); git_index_free(idx); git_repository_free(cloned); git_repository_free(r); git_libgit2_shutdown(); return 0;
}
