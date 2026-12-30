#define _POSIX_C_SOURCE 200809L
#include <libubus.h>
#include <libubox/blobmsg_json.h>
#include <libubox/uloop.h>
#include <libubox/utils.h>
#include <uci.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <signal.h>

static struct ubus_context *bus;
static struct ubus_object object;
static const struct blobmsg_policy modem_policy[]={
 {.name="modem_id",.type=BLOBMSG_TYPE_STRING}
};
static const struct blobmsg_policy policy[]={
 {.name="modem_id",.type=BLOBMSG_TYPE_STRING},
 {.name="endpoint",.type=BLOBMSG_TYPE_STRING},
 {.name="number",.type=BLOBMSG_TYPE_STRING},
 {.name="digit",.type=BLOBMSG_TYPE_STRING},
 {.name="session_id",.type=BLOBMSG_TYPE_UNSPEC},
 {.name="call_revision",.type=BLOBMSG_TYPE_UNSPEC},
 {.name="https_origin",.type=BLOBMSG_TYPE_STRING},
 {.name="address",.type=BLOBMSG_TYPE_STRING},
 {.name="port",.type=BLOBMSG_TYPE_INT32},
 {.name="payload_type",.type=BLOBMSG_TYPE_INT32},
 {.name="id",.type=BLOBMSG_TYPE_STRING},
 {.name="started_at",.type=BLOBMSG_TYPE_UNSPEC},
 {.name="ended_at",.type=BLOBMSG_TYPE_UNSPEC},
 {.name="direction",.type=BLOBMSG_TYPE_STRING},
 {.name="remote_number",.type=BLOBMSG_TYPE_STRING},
 {.name="duration_seconds",.type=BLOBMSG_TYPE_UNSPEC},
 {.name="result",.type=BLOBMSG_TYPE_STRING},
 {.name="caller_id_withheld",.type=BLOBMSG_TYPE_BOOL}
};
struct pending_proxy {
 struct ubus_context *context;
 struct ubus_request_data caller_req;
 struct ubus_request sub_req;
 struct uloop_timeout timeout;
 struct blob_buf reply;
 int has_data;
 int done;
};
static void proxy_finish(struct pending_proxy *pending,int status)
{
 if(pending->done)return;
 pending->done=1;
 uloop_timeout_cancel(&pending->timeout);
 if(!status || pending->has_data)ubus_send_reply(pending->context,&pending->caller_req,pending->reply.head);
 ubus_complete_deferred_request(pending->context,&pending->caller_req,status);
 blob_buf_free(&pending->reply);
 free(pending);
}
static void proxy_data_cb(struct ubus_request *request,int type,struct blob_attr *message)
{
 struct pending_proxy *pending=request->priv;struct blob_attr *item;size_t remaining;(void)type;
 if(!pending || pending->done || !message)return;
 pending->has_data=1;
 blob_for_each_attr(item,message,remaining)blobmsg_add_field(&pending->reply,blobmsg_type(item),blobmsg_name(item),blobmsg_data(item),blobmsg_data_len(item));
}
static void proxy_complete_cb(struct ubus_request *request,int status)
{
 struct pending_proxy *pending=request->priv;
 if(!pending || pending->done)return;
 proxy_finish(pending,status);
}
static void proxy_timeout_cb(struct uloop_timeout *timeout)
{
 struct pending_proxy *pending=container_of(timeout,struct pending_proxy,timeout);
 if(!pending || pending->done)return;
 pending->done=1;
 pending->sub_req.data_cb=NULL;
 pending->sub_req.complete_cb=NULL;
 ubus_abort_request(pending->context,&pending->sub_req);
 ubus_complete_deferred_request(pending->context,&pending->caller_req,UBUS_STATUS_TIMEOUT);
 blob_buf_free(&pending->reply);
 free(pending);
}
static int proxy(struct ubus_context *context,struct ubus_object *obj,struct ubus_request_data *request,const char *method,struct blob_attr *message)
{
 struct blob_attr *modem_arg[1]={0};struct uci_context *uci=uci_alloc_context();struct uci_package *package=NULL;
 struct uci_element *element;struct blob_buf reply={0};
 char target[96]={0};uint32_t id;int count=0,result=UBUS_STATUS_INVALID_ARGUMENT;
 const char *selected=NULL;(void)obj;
 if(message){blobmsg_parse(modem_policy,1,modem_arg,blob_data(message),blob_len(message));if(modem_arg[0])selected=blobmsg_get_string(modem_arg[0]);}
 blob_buf_init(&reply,0);
 void *list=blobmsg_open_array(&reply,"modems");
 if(uci && uci_load(uci,"qmodem_voip",&package)==UCI_OK){
  uci_foreach_element(&package->sections,element){
   struct uci_section *section=uci_to_section(element);
   const char *modem=uci_lookup_option_string(uci,section,"modem_id");
   char name[96];void *entry;
   if(strcmp(section->type,"modem") || !modem || strlen(section->e.name)>48)continue;
   snprintf(name,sizeof(name),"qmodem.voip.%s",section->e.name);
   entry=blobmsg_open_table(&reply,NULL);blobmsg_add_string(&reply,"modem_id",modem);blobmsg_add_string(&reply,"group",section->e.name);
   blobmsg_add_u8(&reply,"running",!ubus_lookup_id(context,name,&id));blobmsg_close_table(&reply,entry);
   if(selected && strcmp(selected,modem))continue;
   strcpy(target,name);count++;
  }
 }
 blobmsg_close_array(&reply,list);
 if(package)uci_unload(uci,package);
 if(uci)uci_free_context(uci);
 if(count!=1){
  if(!strcmp(method,"status")){
   blobmsg_add_string(&reply,"status",count ? "select_modem" : "no_modem");
   blobmsg_add_u8(&reply,"require_modem_id",1);result=0;
  }
 }else if(!ubus_lookup_id(context,target,&id)){
  struct pending_proxy *pending=calloc(1,sizeof(*pending));
  struct blob_attr *item;size_t remaining;
  if(!pending){blob_buf_free(&reply);return UBUS_STATUS_UNKNOWN_ERROR;}
  pending->context=context;
  blob_buf_init(&pending->reply,0);
  blob_for_each_attr(item,reply.head,remaining)blobmsg_add_field(&pending->reply,blobmsg_type(item),blobmsg_name(item),blobmsg_data(item),blobmsg_data_len(item));
  blob_buf_free(&reply);
  result=ubus_invoke_async(context,id,method,message,&pending->sub_req);
  if(result){blob_buf_free(&pending->reply);free(pending);return result;}
  pending->sub_req.data_cb=proxy_data_cb;
  pending->sub_req.complete_cb=proxy_complete_cb;
  pending->sub_req.priv=pending;
  ubus_defer_request(context,request,&pending->caller_req);
  ubus_complete_request_async(context,&pending->sub_req);
  pending->timeout.cb=proxy_timeout_cb;
  uloop_timeout_set(&pending->timeout,35000);
  return 0;
 }
 else result=UBUS_STATUS_NOT_FOUND;
 if(!result)ubus_send_reply(context,request,reply.head);
 blob_buf_free(&reply);return result;
}
#define METHOD(name) UBUS_METHOD(name,proxy,policy)
static const struct ubus_method methods[]={METHOD("status"),METHOD("capabilities"),METHOD("reprobe_audio"),METHOD("enable"),METHOD("disable"),METHOD("originate"),METHOD("answer"),METHOD("reject"),METHOD("hangup"),METHOD("send_dtmf"),METHOD("call_history"),METHOD("delete_call_history"),METHOD("clear_call_history"),METHOD("issue_media_token"),METHOD("issue_socket_session"),METHOD("attach_rtp"),METHOD("release_rtp")};
static struct ubus_object_type type=UBUS_OBJECT_TYPE("qmodem_voip",methods);
static void stop(int signal){(void)signal;uloop_end();}
int main(void){
 if(uloop_init())return 1;
 bus=ubus_connect(NULL);
 if(!bus)return 1;
 ubus_add_uloop(bus);
 object.name="qmodem_voip";object.type=&type;object.methods=methods;object.n_methods=sizeof(methods)/sizeof(methods[0]);
 if(ubus_add_object(bus,&object))return 1;
 signal(SIGTERM,stop);signal(SIGINT,stop);uloop_run();ubus_free(bus);uloop_done();return 0;
}
