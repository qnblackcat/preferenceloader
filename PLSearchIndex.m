#import "PLSearchIndex.h"

#define DEBUG_TAG "PreferenceLoader"
#import "debug.h"

// Private classes, reached through the runtime and these protocols so nothing here links against
// them and a release that renames one makes the index a no-op instead of a crash.
@protocol PLSearchableItemLike <NSObject>
@property (nonatomic, retain) NSString *bundleID;
@property (nonatomic, retain) NSString *classIdentifier;
@property (nonatomic, retain) NSString *identifier;
@property (nonatomic, retain) NSArray *keywords;
@property (nonatomic, retain) NSString *name;
@property (nonatomic, retain) NSNumber *rankingHint;
@property (nonatomic, retain) NSString *url;
- (id)toCSSearchableItem;
@end

@protocol PLSearchableIndexLike <NSObject>
- (void)indexSearchableItems:(NSArray *)items completionHandler:(void (^)(NSError *error))completionHandler;
@end

@protocol PLCoreSpotlightIndexerLike <NSObject>
- (id)prefsSearchableIndex;
- (id)searchableFirstPartyItemClassIdentifier;
- (id)_rankingHintScoreForURL:(id)url;
@end

void PLIndexEntriesForSearch(NSArray<NSDictionary<NSString *, NSString *> *> *entries) {
    Class indexerClass = NSClassFromString(@"PSCoreSpotlightIndexer");
    Class itemClass = NSClassFromString(@"PSSearchableItem");
    if (!indexerClass || !itemClass || ![indexerClass respondsToSelector:@selector(sharedInstance)]) return;

    id<PLCoreSpotlightIndexerLike> indexer = [indexerClass performSelector:@selector(sharedInstance)];
    id<PLSearchableIndexLike> searchableIndex = [indexer prefsSearchableIndex];
    if (!indexer || !searchableIndex) return;

    NSMutableArray *items = [NSMutableArray array];
    for (NSDictionary *entry in entries) {
        NSString *name = entry[@"name"];
        if (![name isKindOfClass:NSString.class] || !name.length) continue;
        NSString *identifier = entry[@"identifier"];
        if (![identifier isKindOfClass:NSString.class] || !identifier.length) identifier = name;

        NSString *escaped = [identifier stringByAddingPercentEncodingWithAllowedCharacters:
                                           [NSCharacterSet URLQueryAllowedCharacterSet]];
        NSString *url = [@"prefs:root=" stringByAppendingString:escaped];

        id<PLSearchableItemLike> item = [[[itemClass alloc] init] autorelease];
        item.url = url;
        item.bundleID = @"com.apple.Preferences";
        item.name = name;
        item.identifier = identifier;
        item.keywords = [NSArray arrayWithObject:name];
        item.rankingHint = [indexer _rankingHintScoreForURL:url];
        item.classIdentifier = [indexer searchableFirstPartyItemClassIdentifier];
        id searchable = [item toCSSearchableItem];
        if (searchable) [items addObject:searchable];
    }
    if (!items.count) return;

    [searchableIndex indexSearchableItems:items completionHandler:^(NSError *error) {
        PLLog(@"search index: %lu items, error=%@", (unsigned long)items.count, error);
    }];
}
