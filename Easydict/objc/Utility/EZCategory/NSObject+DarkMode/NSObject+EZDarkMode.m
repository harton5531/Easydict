//
//  NSObject+EZDarkMode.m
//  Easydict
//
//  Created by tisfeng on 2022/12/7.
//  Copyright © 2022 izual. All rights reserved.
//

#import "NSObject+EZDarkMode.h"

@implementation NSObject (EZDarkMode)

- (BOOL)isDarkMode {
    NSAppearanceName match = [NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[
        NSAppearanceNameDarkAqua, NSAppearanceNameAqua
    ]];
    return [match isEqualToString:NSAppearanceNameDarkAqua];
}

@end
