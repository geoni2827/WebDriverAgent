/**
 * Copyright (c) 2015-present, Facebook, Inc.
 * All rights reserved.
 *
 * This source code is licensed under the BSD-style license found in the
 * LICENSE file in the root directory of this source tree.
 */

#import "FBTouchActionCommands.h"

#import "FBRoute.h"
#import "FBRouteRequest.h"
#import "FBSession.h"
#import "XCUIApplication+FBTouchAction.h"
#import "FBResponsePayload.h"
#import "XCPointerEventPath.h"
#import "XCSynthesizedEventRecord.h"

@implementation FBTouchActionCommands

#pragma mark - <FBCommandHandler>

+ (NSArray *)routes
{
  return
  @[
    [[FBRoute POST:@"/actions"] respondWithTarget:self action:@selector(handlePerformW3CTouchActions:)],
    [[FBRoute POST:@"/wda/fastActions"] respondWithTarget:self action:@selector(handleFastActions:)],
  ];
}

#pragma mark - Commands

+ (id<FBResponsePayload>)handlePerformW3CTouchActions:(FBRouteRequest *)request
{
  XCUIApplication *application = request.session.activeApplication;
  NSArray *actions = (NSArray *)request.arguments[@"actions"];
  NSError *error;
  if (![application fb_performW3CActions:actions elementCache:request.session.elementCache error:&error]) {
    return FBResponseWithUnknownError(error);
  }
  return FBResponseWithOK();
}

// Fast path for agent use: build ONE synthesized event record from a list of
// steps and synthesize it directly. This skips the W3C synthesizer, the
// active-application snapshot, fb_waitUntilStable and the run-loop spinner
// polling in FBXCTestDaemonsProxy. Steps:
//   {"type":"tap","x":187,"y":600,"holdMs":50,"gapMs":50}
//   {"type":"swipe","x":187,"y":600,"toX":187,"toY":300,"durationMs":300,"gapMs":50}
//   {"type":"type","text":"hello","gapMs":50}
//   {"type":"wait","ms":300}
+ (id<FBResponsePayload>)handleFastActions:(FBRouteRequest *)request
{
  NSArray *steps = (NSArray *)request.arguments[@"steps"];
  if (![steps isKindOfClass:NSArray.class] || steps.count == 0) {
    return FBResponseWithUnknownError([NSError errorWithDomain:@"FBFastActions" code:1
      userInfo:@{NSLocalizedDescriptionKey: @"steps must be a non-empty array"}]);
  }
  XCSynthesizedEventRecord *record = [[XCSynthesizedEventRecord alloc] initWithName:@"Fast Actions"];
  NSTimeInterval t = 0;
  for (NSDictionary *step in steps) {
    NSString *type = step[@"type"];
    NSTimeInterval gap = ([step[@"gapMs"] doubleValue] ?: 50) / 1000.0;
    if ([type isEqualToString:@"wait"]) {
      t += [step[@"ms"] doubleValue] / 1000.0;
      continue;
    }
    if ([type isEqualToString:@"type"]) {
      XCPointerEventPath *path = [[XCPointerEventPath alloc] initForTextInput];
      [path typeText:step[@"text"] ?: @"" atOffset:t typingSpeed:60 shouldRedact:NO];
      [record addPointerEventPath:path];
      t += gap;
      continue;
    }
    CGPoint start = CGPointMake([step[@"x"] doubleValue], [step[@"y"] doubleValue]);
    XCPointerEventPath *path = [[XCPointerEventPath alloc] initForTouchAtPoint:start offset:t];
    [path pressDownAtOffset:t];
    if ([type isEqualToString:@"swipe"]) {
      NSTimeInterval duration = ([step[@"durationMs"] doubleValue] ?: 300) / 1000.0;
      CGPoint end = CGPointMake([step[@"toX"] doubleValue], [step[@"toY"] doubleValue]);
      [path moveToPoint:end atOffset:t + duration];
      [path liftUpAtOffset:t + duration];
      t += duration + gap;
    } else { // tap (default)
      NSTimeInterval hold = ([step[@"holdMs"] doubleValue] ?: 50) / 1000.0;
      [path liftUpAtOffset:t + hold];
      t += hold + gap;
    }
    [record addPointerEventPath:path];
  }
  NSError *error = nil;
  NSDate *started = [NSDate date];
  if (![record synthesizeWithError:&error]) {
    return FBResponseWithUnknownError(error);
  }
  return FBResponseWithObject(@{@"synthesizeMs": @((NSInteger)(-[started timeIntervalSinceNow] * 1000)),
                                @"steps": @(steps.count)});
}

@end
