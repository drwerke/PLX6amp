// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Favorites: the server's user rating (0-10, two points a star). 5 stars = heart.
#import <UIKit/UIKit.h>
#import "MPBrowse.h"

#define MP_FAVORITE 8          // "Favorites" lists tracks rated 4 stars or more

extern NSString *const MPRatingChanged;
extern NSString *const MPFavoritesPath;

@interface MPRating : NSObject
+ (float)ratingFor:(NSDictionary *)track;                   // 0 = not rated
+ (void)refresh:(NSDictionary *)track;                      // asks the server, in case it was changed elsewhere
+ (void)set:(float)rating for:(NSDictionary *)track;        // 0 = remove; saved, shown at once, sent when possible
+ (void)heart:(NSDictionary *)track from:(UIView *)view;    // never overwrites a partial rating: it opens the menu
+ (void)choose:(NSDictionary *)track from:(UIView *)view;   // menu with the stars
+ (UIImage *)heartImage:(float)rating;
@end

@interface MPFavoritesController : MPListController
@end
