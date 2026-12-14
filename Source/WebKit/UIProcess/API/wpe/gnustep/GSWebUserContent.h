/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* What an application adds to the pages of a WebView: scripts that run in
 * every page it loads, and handlers that scripts send messages to. With
 * these an application gives pages features WebKit does not have itself.
 *
 * A script runs in the page's own world, as the page's scripts do, or in a
 * world of its own: it shares the page's document there, but not its
 * JavaScript objects, so the page can neither see nor change what it does.
 * A handler belongs to one world and is reachable only from scripts in it,
 * as window.webkit.messageHandlers.<name>.postMessage(body), which returns
 * a promise of the handler's reply. Everything runs on the main thread. */
#import <Foundation/Foundation.h>

@class WebView;
@class WebUserContentController;

typedef enum {
    WebUserScriptInjectAtDocumentStart,   /* before any of the page's scripts */
    WebUserScriptInjectAtDocumentEnd      /* once the document is parsed */
} WebUserScriptInjectionTime;

@interface WebUserScript : NSObject
{
    void *_script;   /* WebKitUserScript */
    NSString *_source;
}
/* worldName nil: the page's own world. */
- (id)initWithSource:(NSString *)source
       injectionTime:(WebUserScriptInjectionTime)injectionTime
    forMainFrameOnly:(BOOL)forMainFrameOnly
           worldName:(NSString *)worldName;
- (NSString *)source;
@end

/* One postMessage() of a script. */
@interface WebScriptMessage : NSObject
{
    NSString *_name;
    id _body;
    WebView *_webView;
}
- (NSString *)name;
/* The message as JSON gives it: NSDictionary, NSArray, NSString, NSNumber
 * or NSNull; nil for undefined. */
- (id)body;
/* The view whose page sent it. */
- (WebView *)webView;
@end

/* The answer to one message; one of these, once, now or later. A message
 * never answered gets undefined when the reply goes. */
@protocol WebScriptMessageReply <NSObject>
/* object: what NSJSONSerialization can write, or nil for null. */
- (void)replyWithObject:(id)object;
/* The promise is rejected with an Error of this message. */
- (void)replyWithErrorMessage:(NSString *)message;
@end

@protocol WebScriptMessageHandler <NSObject>
- (void)userContentController:(WebUserContentController *)controller
      didReceiveScriptMessage:(WebScriptMessage *)message
                        reply:(id<WebScriptMessageReply>)reply;
@end

/* Each WebView has one, for the pages it loads from then on: scripts added
 * run from the next page on. */
@interface WebUserContentController : NSObject
{
    void *_manager;          /* WebKitUserContentManager */
    WebView *_webView;       /* unretained: it owns this */
    NSMutableDictionary *_handlers;   /* name -> GSWebScriptHandlerEntry */
    NSMutableArray *_scripts;
}
- (void)addUserScript:(WebUserScript *)script;
- (NSArray *)userScripts;
- (void)removeAllUserScripts;
/* worldName nil: the page's own world. A name already taken, in any world,
 * raises NSInvalidArgumentException: WebKit tells messages apart by name
 * alone. The handler is retained until it is removed or the view goes. */
- (void)addScriptMessageHandler:(id<WebScriptMessageHandler>)handler
                           name:(NSString *)name
                      worldName:(NSString *)worldName;
- (void)removeScriptMessageHandlerForName:(NSString *)name worldName:(NSString *)worldName;
@end
