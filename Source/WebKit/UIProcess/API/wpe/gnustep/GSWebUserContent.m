/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "GSWebUserContentInternal.h"
#import "WebView.h"

@interface WebUserScript (Private)
- (WebKitUserScript *)_script;
@end

@interface WebScriptMessage (Private)
- (id)_initWithName:(NSString *)name body:(id)body webView:(WebView *)webView;
@end

@interface WebUserContentController (Private)
- (WebView *)_webView;
@end

@implementation WebUserScript

- (id)initWithSource:(NSString *)source
       injectionTime:(WebUserScriptInjectionTime)injectionTime
    forMainFrameOnly:(BOOL)forMainFrameOnly
           worldName:(NSString *)worldName
{
    WebKitUserContentInjectedFrames frames;
    WebKitUserScriptInjectionTime when;

    if (!(self = [super init])) {
        return nil;
    }
    _source = [source copy];
    frames = forMainFrameOnly ? WEBKIT_USER_CONTENT_INJECT_TOP_FRAME
                              : WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES;
    when = injectionTime == WebUserScriptInjectAtDocumentStart
        ? WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START : WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_END;
    if (worldName) {
        _script = webkit_user_script_new_for_world([source UTF8String], frames, when,
                                                   [worldName UTF8String], NULL, NULL);
    } else {
        _script = webkit_user_script_new([source UTF8String], frames, when, NULL, NULL);
    }
    return self;
}

- (void)dealloc
{
    webkit_user_script_unref(_script);
    [_source release];
    [super dealloc];
}

- (NSString *)source { return _source; }

- (WebKitUserScript *)_script { return _script; }

@end

@implementation WebScriptMessage

- (id)_initWithName:(NSString *)name body:(id)body webView:(WebView *)webView
{
    if ((self = [super init])) {
        _name = [name copy];
        _body = [body retain];
        _webView = [webView retain];
    }
    return self;
}

- (void)dealloc
{
    [_name release];
    [_body release];
    [_webView release];
    [super dealloc];
}

- (NSString *)name { return _name; }
- (id)body { return _body; }
- (WebView *)webView { return _webView; }

@end

/* Holds WebKit's reply until the handler answers. */
@interface GSWebScriptMessageReply : NSObject <WebScriptMessageReply>
{
    WebKitScriptMessageReply *_reply;
    JSCContext *_context;
}
- (id)initWithReply:(WebKitScriptMessageReply *)reply context:(JSCContext *)context;
@end

@implementation GSWebScriptMessageReply

- (id)initWithReply:(WebKitScriptMessageReply *)reply context:(JSCContext *)context
{
    if ((self = [super init])) {
        _reply = webkit_script_message_reply_ref(reply);
        _context = JSC_CONTEXT(g_object_ref(context));
    }
    return self;
}

- (void)_done
{
    webkit_script_message_reply_unref(_reply);
    _reply = NULL;
}

- (void)dealloc
{
    /* Unanswered, WebKit answers undefined. */
    if (_reply) {
        [self _done];
    }
    g_object_unref(_context);
    [super dealloc];
}

- (void)replyWithObject:(id)object
{
    JSCValue *value;

    if (!_reply) {
        [NSException raise:NSInternalInconsistencyException format:@"script message answered twice"];
    }
    if (object) {
        /* Wrapped in an array: JSON writers need a container at the top. */
        NSData *json = [NSJSONSerialization dataWithJSONObject:[NSArray arrayWithObject:object]
                                                       options:0 error:NULL];
        NSString *s = json ? [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]
                                 autorelease] : nil;
        JSCValue *array;
        if (!s) {
            [NSException raise:NSInvalidArgumentException
                        format:@"a script message reply must be JSON: %@", object];
        }
        array = jsc_value_new_from_json(_context, [s UTF8String]);
        value = jsc_value_object_get_property_at_index(array, 0);
        g_object_unref(array);
    } else {
        value = jsc_value_new_null(_context);
    }
    webkit_script_message_reply_return_value(_reply, value);
    g_object_unref(value);
    [self _done];
}

- (void)replyWithErrorMessage:(NSString *)message
{
    if (!_reply) {
        [NSException raise:NSInternalInconsistencyException format:@"script message answered twice"];
    }
    webkit_script_message_reply_return_error_message(_reply, [message UTF8String]);
    [self _done];
}

@end

/* One registered handler, the data of its signal connection. */
@interface GSWebScriptHandlerEntry : NSObject
{
@public
    NSString *name;
    NSString *world;
    id<WebScriptMessageHandler> handler;
    WebUserContentController *controller;   /* unretained: it owns this */
    gulong signal;
}
@end

@implementation GSWebScriptHandlerEntry
- (void)dealloc
{
    [name release];
    [world release];
    [(id)handler release];
    [super dealloc];
}
@end

static id bodyOfValue(JSCValue *value)
{
    char *json = jsc_value_to_json(value, 0);
    id body = nil;

    if (json) {
        NSData *data = [NSData dataWithBytes:json length:strlen(json)];
        body = [NSJSONSerialization JSONObjectWithData:data
                                               options:NSJSONReadingAllowFragments error:NULL];
        g_free(json);
    }
    return body;
}

static gboolean onScriptMessage(WebKitUserContentManager *manager, JSCValue *value,
                                WebKitScriptMessageReply *reply, gpointer data)
{
    GSWebScriptHandlerEntry *entry = data;
    WebUserContentController *controller = entry->controller;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    GSWebScriptMessageReply *answer =
        [[[GSWebScriptMessageReply alloc] initWithReply:reply
                                                context:jsc_value_get_context(value)] autorelease];
    WebScriptMessage *message =
        [[[WebScriptMessage alloc] _initWithName:entry->name body:bodyOfValue(value)
                                         webView:[controller _webView]] autorelease];

    (void)manager;
    /* The handler may remove itself while it runs. */
    [[entry retain] autorelease];
    [entry->handler userContentController:controller didReceiveScriptMessage:message
                                    reply:answer];
    [pool release];
    return TRUE;
}

@implementation WebUserContentController

- (id)_initWithManager:(WebKitUserContentManager *)manager webView:(WebView *)webView
{
    if ((self = [super init])) {
        _manager = g_object_ref(manager);
        _webView = webView;
        _handlers = [[NSMutableDictionary alloc] init];
        _scripts = [[NSMutableArray alloc] init];
    }
    return self;
}

- (WebView *)_webView { return _webView; }

- (void)_webViewWillGo
{
    NSEnumerator *e = [[_handlers allKeys] objectEnumerator];
    NSString *name;

    while ((name = [e nextObject])) {
        GSWebScriptHandlerEntry *entry = [_handlers objectForKey:name];
        [self removeScriptMessageHandlerForName:name worldName:entry->world];
    }
    _webView = nil;
}

- (void)dealloc
{
    [self _webViewWillGo];
    [_handlers release];
    [_scripts release];
    g_object_unref(_manager);
    [super dealloc];
}

- (void)addUserScript:(WebUserScript *)script
{
    webkit_user_content_manager_add_script(_manager, [script _script]);
    [_scripts addObject:script];
}

- (NSArray *)userScripts
{
    return [[_scripts copy] autorelease];
}

- (void)removeAllUserScripts
{
    webkit_user_content_manager_remove_all_scripts(_manager);
    [_scripts removeAllObjects];
}

- (void)addScriptMessageHandler:(id<WebScriptMessageHandler>)handler
                           name:(NSString *)name
                      worldName:(NSString *)worldName
{
    GSWebScriptHandlerEntry *entry;
    char *detailed;

    if ([_handlers objectForKey:name]) {
        [NSException raise:NSInvalidArgumentException
                    format:@"a script message handler named %@ is already there", name];
    }
    entry = [[[GSWebScriptHandlerEntry alloc] init] autorelease];
    entry->name = [name copy];
    entry->world = [worldName copy];
    entry->handler = [(id)handler retain];
    entry->controller = self;
    /* Connected before registering, so that no message goes unheard. */
    detailed = g_strdup_printf("script-message-with-reply-received::%s", [name UTF8String]);
    entry->signal = g_signal_connect(_manager, detailed, G_CALLBACK(onScriptMessage), entry);
    g_free(detailed);
    if (!webkit_user_content_manager_register_script_message_handler_with_reply(
            _manager, [name UTF8String], [worldName UTF8String])) {
        g_signal_handler_disconnect(_manager, entry->signal);
        [NSException raise:NSInvalidArgumentException
                    format:@"WebKit refused the script message handler %@", name];
    }
    [_handlers setObject:entry forKey:name];
}

- (void)removeScriptMessageHandlerForName:(NSString *)name worldName:(NSString *)worldName
{
    GSWebScriptHandlerEntry *entry = [_handlers objectForKey:name];

    if (!entry || !(worldName == entry->world || [worldName isEqualToString:entry->world])) {
        return;
    }
    webkit_user_content_manager_unregister_script_message_handler(_manager, [name UTF8String],
                                                                  [worldName UTF8String]);
    g_signal_handler_disconnect(_manager, entry->signal);
    [_handlers removeObjectForKey:name];
}

@end
