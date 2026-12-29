#include "BloodApp.h"
#include "LNReaderBlood.h"
#include <assert.h>
#include <string.h>
#include <stdio.h>
int main(void) {
    assert(blood_thread_enter()==0 && lnr_blood_abi_version()==1 && blood_last_trap_code()==0);
    assert(lnr_product_ui_thread_enter()==0 && lnr_product_ui_abi()==1 && lnr_product_ui_last_trap_code()==0);
    uint64_t a=lnr_product_open(), b=lnr_product_open();
    assert(a && b && a!=b && !lnr_product_ui_last_trap_code());
    const char* p="{\"rows\":[{\"id\":37,\"title\":\"Real host projection\",\"subtitle\":\"Metadata\",\"cover\":true,\"showsTitle\":true,\"supportsOptions\":true}],\"columns\":1,\"grid\":false,\"tabs\":false,\"selected\":0,\"status\":\"\",\"hasMore\":false,\"options\":true,\"dark\":true,\"scale\":1}";
    assert(lnr_product_project(a,(const uint8_t*)p,strlen(p)) && !lnr_product_ui_last_trap_code());
    assert(!lnr_product_project(a,(const uint8_t*)"bad",3) && !lnr_product_ui_last_trap_code());
    (void)lnr_product_event(a,2,0,320*16,640*16,1,true);
    assert(!lnr_product_ui_last_trap_code() && blood_last_trap_code()==0);
    lnreader_productui_Action action;
    assert(lnr_product_action(a, &action) && action.kind == 4 && action.id == 37);
    assert(!lnr_product_ui_last_trap_code());
    assert(!lnr_product_project(0,(const uint8_t*)p,strlen(p)) && !lnr_product_ui_last_trap_code());
    // Exercise the shipping route/data ABI, not the old demo projection.
    const char* topic = "route";
    const char* root = "{\"kind\":\"library\",\"id\":0,\"aux\":0}";
    assert(lnr_product_data(b,(const uint8_t*)topic,strlen(topic),(const uint8_t*)root,strlen(root)));
    assert(!lnr_product_data(b,(const uint8_t*)topic,strlen(topic),(const uint8_t*)root,strlen(root)));
    uint64_t n = lnr_product_command(b,NULL,0);
    uint8_t payload[2048] = {0};
    assert(n>0 && n < sizeof(payload));
    assert(lnr_product_command(b,payload,n-1)==n && lnr_product_command(b,NULL,0)==n);
    assert(lnr_product_command(b,payload,n)==n);
    assert(strstr((const char*)payload,"shell.route"));
    // A real service host can navigate from an imported/deep-linked book.
    const char* link = "{\"kind\":\"entry\",\"id\":931,\"aux\":0}";
    assert(lnr_product_data(b,(const uint8_t*)"navigate",8,(const uint8_t*)link,strlen(link)));
    bool observed_entry=false;
    for (;;) {
        uint64_t size=lnr_product_command(b,NULL,0);
        if (!size) break;
        assert(size < sizeof(payload));
        memset(payload,0,sizeof(payload));
        assert(lnr_product_command(b,payload,size)==size);
        if (strstr((const char*)payload,"entry.open") && strstr((const char*)payload,"931")) observed_entry=true;
    }
    assert(observed_entry && !lnr_product_ui_last_trap_code());
    assert(lnr_product_close(a) && lnr_product_close(b) && !lnr_product_ui_last_trap_code());
    lnr_product_ui_thread_leave(); blood_thread_leave();
    puts("PASS: actual prefixed UI runtime and core static archive coexist; real projection ABI accepts data, rejects malformed/stale handles.");
}
