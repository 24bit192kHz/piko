#import "PikoCountryList.h"

/// `code:alpha-3:name|other names;` — the core's FLAG_DATA (core/src/countries.rs) with ISO alpha-3 codes
/// for the search, and the name to show and store first. A two-letter code is a regional-indicator flag,
/// a longer one (England, Scotland, Wales) a subdivision flag.
static NSString *const kPikoCountryData =
    @"AD:AND:Andorra;AE:ARE:United Arab Emirates|uae;AF:AFG:Afghanistan;AG:ATG:Antigua and Barbuda;AI:AIA:Anguilla;AL:ALB:Albania;AM:ARM:Armenia;"
    "AO:AGO:Angola;AQ:ATA:Antarctica;AR:ARG:Argentina;AS:ASM:American Samoa;AT:AUT:Austria;AU:AUS:Australia;AW:ABW:Aruba;"
    "AX:ALA:Aland Islands|åland islands;AZ:AZE:Azerbaijan;BA:BIH:Bosnia and Herzegovina|bosnia;BB:BRB:Barbados;BD:BGD:Bangladesh;BE:BEL:Belgium;"
    "BF:BFA:Burkina Faso;BG:BGR:Bulgaria;BH:BHR:Bahrain;BI:BDI:Burundi;BJ:BEN:Benin;BL:BLM:Saint Barthelemy|saint barthélemy;BM:BMU:Bermuda;"
    "BN:BRN:Brunei|brunei darussalam;BO:BOL:Bolivia|bolivia (plurinational state of);BQ:BES:Bonaire|bonaire, sint eustatius and saba;BR:BRA:Brazil;"
    "BS:BHS:Bahamas;BT:BTN:Bhutan;BV:BVT:Bouvet Island;BW:BWA:Botswana;BY:BLR:Belarus;BZ:BLZ:Belize;CA:CAN:Canada;CC:CCK:Cocos (Keeling) Islands;"
    "CD:COD:Democratic Republic of the Congo|congo-kinshasa|dr congo;CF:CAF:Central African Republic;CG:COG:Republic of the Congo|congo|congo-brazzaville;"
    "CH:CHE:Switzerland;CI:CIV:Ivory Coast|ivoire|cote d'ivoire|cote divoire;CK:COK:Cook Islands;CL:CHL:Chile;CM:CMR:Cameroon;CN:CHN:China;CO:COL:Colombia;"
    "CR:CRI:Costa Rica;CU:CUB:Cuba;CV:CPV:Cape Verde|cabo verde;CW:CUW:Curaçao|curacao;CX:CXR:Christmas Island;CY:CYP:Cyprus;CZ:CZE:Czechia|czech republic;"
    "DE:DEU:Germany;DJ:DJI:Djibouti;DK:DNK:Denmark;DM:DMA:Dominica;DO:DOM:Dominican Republic;DZ:DZA:Algeria;EC:ECU:Ecuador;EE:EST:Estonia;EG:EGY:Egypt;"
    "EH:ESH:Western Sahara;ER:ERI:Eritrea;ES:ESP:Spain;ET:ETH:Ethiopia;FI:FIN:Finland;FJ:FJI:Fiji;FK:FLK:Falkland Islands|falkland islands (malvinas);"
    "FM:FSM:Micronesia|federated states of micronesia|micronesia (federated states of);FO:FRO:Faroe Islands;FR:FRA:France;GA:GAB:Gabon;"
    "GB:GBR:United Kingdom|britain|great britain|uk|united kingdom of great britain and northern ireland;GD:GRD:Grenada;GE:GEO:Georgia;"
    "GF:GUF:French Guiana;GG:GGY:Guernsey;GH:GHA:Ghana;GI:GIB:Gibraltar;GL:GRL:Greenland;GM:GMB:Gambia;GN:GIN:Guinea;GP:GLP:Guadeloupe;"
    "GQ:GNQ:Equatorial Guinea;GR:GRC:Greece;GS:SGS:South Georgia and the South Sandwich Islands;GT:GTM:Guatemala;GU:GUM:Guam;GW:GNB:Guinea-Bissau;"
    "GY:GUY:Guyana;HK:HKG:Hong Kong|china, hong kong special administrative region;HM:HMD:Heard Island and McDonald Islands;HN:HND:Honduras;HR:HRV:Croatia;"
    "HT:HTI:Haiti;HU:HUN:Hungary;ID:IDN:Indonesia;IE:IRL:Ireland;IL:ISR:Israel;IM:IMN:Isle of Man;IN:IND:India;IO:IOT:British Indian Ocean Territory;"
    "IQ:IRQ:Iraq;IR:IRN:Iran|iran (islamic republic of);IS:ISL:Iceland;IT:ITA:Italy;JE:JEY:Jersey;JM:JAM:Jamaica;JO:JOR:Jordan;JP:JPN:Japan;KE:KEN:Kenya;"
    "KG:KGZ:Kyrgyzstan;KH:KHM:Cambodia;KI:KIR:Kiribati;KM:COM:Comoros;KN:KNA:Saint Kitts and Nevis;KP:PRK:North Korea|s republic of korea;"
    "KR:KOR:South Korea|korea|republic of korea;KW:KWT:Kuwait;KY:CYM:Cayman Islands;KZ:KAZ:Kazakhstan;LA:LAO:Laos|s democratic republic;LB:LBN:Lebanon;"
    "LC:LCA:Saint Lucia;LI:LIE:Liechtenstein;LK:LKA:Sri Lanka;LR:LBR:Liberia;LS:LSO:Lesotho;LT:LTU:Lithuania;LU:LUX:Luxembourg;LV:LVA:Latvia;LY:LBY:Libya;"
    "MA:MAR:Morocco;MC:MCO:Monaco;MD:MDA:Moldova|republic of moldova;ME:MNE:Montenegro;MF:MAF:Saint Martin|saint martin (french part);MG:MDG:Madagascar;"
    "MH:MHL:Marshall Islands;MK:MKD:North Macedonia|macedonia;ML:MLI:Mali;MM:MMR:Myanmar|burma;MN:MNG:Mongolia;"
    "MO:MAC:Macao|china, macao special administrative region|macau;MP:MNP:Northern Mariana Islands;MQ:MTQ:Martinique;MR:MRT:Mauritania;MS:MSR:Montserrat;"
    "MT:MLT:Malta;MU:MUS:Mauritius;MV:MDV:Maldives;MW:MWI:Malawi;MX:MEX:Mexico;MY:MYS:Malaysia;MZ:MOZ:Mozambique;NA:NAM:Namibia;NC:NCL:New Caledonia;"
    "NE:NER:Niger;NF:NFK:Norfolk Island;NG:NGA:Nigeria;NI:NIC:Nicaragua;NL:NLD:Netherlands|netherlands (kingdom of the);NO:NOR:Norway;NP:NPL:Nepal;"
    "NR:NRU:Nauru|naoero;NU:NIU:Niue;NZ:NZL:New Zealand;OM:OMN:Oman;PA:PAN:Panama;PE:PER:Peru;PF:PYF:French Polynesia;PG:PNG:Papua New Guinea;"
    "PH:PHL:Philippines;PK:PAK:Pakistan;PL:POL:Poland;PM:SPM:Saint Pierre and Miquelon;PN:PCN:Pitcairn;PR:PRI:Puerto Rico;"
    "PS:PSE:Palestine|state of palestine;PT:PRT:Portugal;PW:PLW:Palau;PY:PRY:Paraguay;QA:QAT:Qatar;RE:REU:Réunion|reunion;RO:ROU:Romania;RS:SRB:Serbia;"
    "RU:RUS:Russia|russian federation;RW:RWA:Rwanda;SA:SAU:Saudi Arabia;SB:SLB:Solomon Islands;SC:SYC:Seychelles;SD:SDN:Sudan;SE:SWE:Sweden;"
    "SG:SGP:Singapore;SH:SHN:Saint Helena;SI:SVN:Slovenia;SJ:SJM:Svalbard and Jan Mayen|svalbard|svalbard and jan mayen islands;SK:SVK:Slovakia;"
    "SL:SLE:Sierra Leone;SM:SMR:San Marino;SN:SEN:Senegal;SO:SOM:Somalia;SR:SUR:Suriname;SS:SSD:South Sudan;"
    "ST:STP:Sao Tome and Principe|são tomé and príncipe;SV:SLV:El Salvador;SX:SXM:Sint Maarten|sint maarten (dutch part);SY:SYR:Syria|syrian arab republic;"
    "SZ:SWZ:Eswatini|swaziland;TC:TCA:Turks and Caicos Islands;TD:TCD:Chad;TF:ATF:French Southern Territories;TG:TGO:Togo;TH:THA:Thailand;"
    "TJ:TJK:Tajikistan;TK:TKL:Tokelau;TL:TLS:Timor-Leste|east timor;TM:TKM:Turkmenistan;TN:TUN:Tunisia;TO:TON:Tonga;TR:TUR:Turkey|türkiye;"
    "TT:TTO:Trinidad and Tobago;TV:TUV:Tuvalu;TW:TWN:Taiwan;TZ:TZA:Tanzania|united republic of tanzania;UA:UKR:Ukraine;UG:UGA:Uganda;"
    "UM:UMI:United States Minor Outlying Islands;US:USA:United States|united states of america|us|usa;UY:URY:Uruguay;UZ:UZB:Uzbekistan;"
    "VA:VAT:Vatican City|holy see;VC:VCT:Saint Vincent and the Grenadines;VE:VEN:Venezuela|venezuela (bolivarian republic of);"
    "VG:VGB:British Virgin Islands;VI:VIR:U.S. Virgin Islands|united states virgin islands|us virgin islands;VN:VNM:Vietnam|viet nam;VU:VUT:Vanuatu;"
    "WF:WLF:Wallis and Futuna|wallis and futuna islands;WS:WSM:Samoa;XK:XKX:Kosovo;YE:YEM:Yemen;YT:MYT:Mayotte;ZA:ZAF:South Africa;ZM:ZMB:Zambia;"
    "ZW:ZWE:Zimbabwe;gbeng::England;gbsct::Scotland;gbwls::Wales;";

@interface PikoCountry ()
@property (nonatomic) NSString *name, *flag, *localName;
@property (nonatomic) NSArray<NSString *> *codes;  // folded ISO codes
@property (nonatomic) NSArray<NSString *> *names;  // folded: English first, then the others, then localized
@property (nonatomic) NSArray<NSString *> *entries;  // what selecting it adds to the setting
@end

@implementation PikoCountry
@end

/// Case, accents, variation selectors and extra spaces do not matter when matching.
static NSString *PikoFold(NSString *s) {
    s = [s stringByReplacingOccurrencesOfString:@"️" withString:@"" options:NSLiteralSearch range:NSMakeRange(0, s.length)];
    s = [s stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch
                               locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    s = [s stringByReplacingOccurrencesOfString:@"’" withString:@"'"];
    NSMutableArray *words = [[s componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] mutableCopy];
    [words removeObject:@""];
    return [words componentsJoinedByString:@" "];
}

static NSString *PikoFlagEmoji(NSString *code) {
    NSMutableData *d = [NSMutableData data];
    void (^add)(UTF32Char) = ^(UTF32Char c) {
        uint32_t le = CFSwapInt32HostToLittle(c);
        [d appendBytes:&le length:4];
    };
    if (code.length == 2) {
        for (NSUInteger i = 0; i < 2; i++) add(0x1F1E6 + [code characterAtIndex:i] - 'A');
    } else {
        // A black flag, the code in tag letters, the end tag.
        add(0x1F3F4);
        for (NSUInteger i = 0; i < code.length; i++) add(0xE0000 + [code characterAtIndex:i]);
        add(0xE007F);
    }
    return [[NSString alloc] initWithData:d encoding:NSUTF32LittleEndianStringEncoding];
}

NSArray<PikoCountry *> *PikoRegions(void) {
    static NSArray *regions;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *list = [NSMutableArray array];
        for (NSString *name in @[@"Africa", @"Americas", @"Asia", @"Central Asia", @"East Asia", @"Europe", @"Europe non-EU",
                                 @"Latin America", @"North America", @"North Asia", @"Oceania", @"South Asia", @"Southeast Asia",
                                 @"West Asia"]) {
            PikoCountry *c = [PikoCountry new];
            c.name = name;
            c.codes = @[];
            c.names = @[PikoFold(name)];
            // The core shows the EU flag for European regions, and a blocked EU flag blocks them.
            if ([name isEqualToString:@"Europe"]) c.names = @[PikoFold(name), @"european union", PikoFlagEmoji(@"EU")];
            c.entries = @[name];
            [list addObject:c];
        }
        regions = list;
    });
    return regions;
}

NSArray<PikoCountry *> *PikoCountries(void) {
    static NSArray *countries;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSLocale *device = [NSLocale localeWithLocaleIdentifier:NSLocale.preferredLanguages.firstObject ?: @"en"];
        NSMutableArray<PikoCountry *> *list = [NSMutableArray array];
        for (NSString *row in [kPikoCountryData componentsSeparatedByString:@";"]) {
            NSArray<NSString *> *parts = [row componentsSeparatedByString:@"|"];
            NSArray<NSString *> *head = [parts.firstObject componentsSeparatedByString:@":"];
            if (head.count != 3) continue;
            NSString *code = head[0];
            PikoCountry *c = [PikoCountry new];
            c.name = head[2];
            c.flag = PikoFlagEmoji(code);
            c.codes = code.length == 2 ? @[PikoFold(code), PikoFold(head[1])] : @[];
            NSMutableArray *names = [NSMutableArray arrayWithObject:PikoFold(c.name)];
            for (NSUInteger i = 1; i < parts.count; i++) [names addObject:PikoFold(parts[i])];
            NSString *local = code.length == 2 ? [device localizedStringForCountryCode:code] : nil;
            if (local.length && ![PikoFold(local) isEqualToString:names.firstObject]) {
                c.localName = local;
                [names addObject:PikoFold(local)];
            }
            c.names = names;
            // The core blocks by the exact name X sends, or by the flag. Where X may spell a country more
            // than one way (Turkey, Türkiye), the flag goes in too, so every spelling is hidden.
            c.entries = parts.count > 1 ? @[c.name, c.flag] : @[c.name];
            [list addObject:c];
        }
        [list sortUsingComparator:^NSComparisonResult(PikoCountry *a, PikoCountry *b) {
            return [a.name localizedCaseInsensitiveCompare:b.name];
        }];
        countries = list;
    });
    return countries;
}

/// 0 for an exact code, name or flag; 1 a name starting with it; 2 a word starting with it; 3 inside a name.
static NSInteger PikoMatchRank(PikoCountry *c, NSString *q) {
    if ([c.codes containsObject:q] || [c.names containsObject:q] || [c.flag isEqualToString:q]) return 0;
    NSInteger best = NSNotFound;
    NSString *word = [@" " stringByAppendingString:q];
    for (NSString *n in c.names) {
        if ([n hasPrefix:q]) return 1;
        if ([n containsString:word]) best = MIN(best, 2);
        else if ([n containsString:q]) best = MIN(best, 3);
    }
    return best;
}

NSArray<PikoCountry *> *PikoCountrySearch(NSArray<PikoCountry *> *list, NSString *query) {
    NSString *q = PikoFold(query ?: @"");
    if (!q.length) return list;
    NSMutableArray *ranked[4] = {[NSMutableArray array], [NSMutableArray array], [NSMutableArray array], [NSMutableArray array]};
    for (PikoCountry *c in list) {
        NSInteger r = PikoMatchRank(c, q);
        if (r != NSNotFound) [ranked[r] addObject:c];
    }
    NSMutableArray *out = [NSMutableArray array];
    for (int r = 0; r < 4; r++) [out addObjectsFromArray:ranked[r]];
    return out;
}

/// The country or region a setting's entry means (by name, another spelling or flag), or nil.
static PikoCountry *PikoCountryOfEntry(NSString *entry) {
    static NSDictionary<NSString *, PikoCountry *> *index;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        for (PikoCountry *c in [PikoRegions() arrayByAddingObjectsFromArray:PikoCountries()]) {
            if (c.flag) d[c.flag] = c;
            // The device-language name is only for searching: the core does not know it.
            NSUInteger known = c.localName ? c.names.count - 1 : c.names.count;
            for (NSUInteger i = 0; i < known; i++) d[c.names[i]] = c;
        }
        index = d;
    });
    return index[PikoFold(entry)];
}

/// The setting's entries, split and trimmed as the core does.
static NSArray<NSString *> *PikoEntries(NSString *setting) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *s in [setting componentsSeparatedByString:@","]) {
        NSString *e = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (e.length) [out addObject:e];
    }
    return out;
}

NSArray *PikoCountrySelection(NSString *setting) {
    NSMutableOrderedSet *out = [NSMutableOrderedSet orderedSet];
    for (NSString *e in PikoEntries(setting)) [out addObject:PikoCountryOfEntry(e) ?: (id)e];
    return out.array;
}

NSString *PikoCountrySettingWith(NSString *setting, id item, BOOL on) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    BOOL had = NO;
    for (NSString *e in PikoEntries(setting)) {
        BOOL same = [(PikoCountryOfEntry(e) ?: (id)e) isEqual:item];
        had |= same;
        if (on || !same) [out addObject:e];
    }
    if (on && !had) {
        if ([item isKindOfClass:PikoCountry.class]) [out addObjectsFromArray:((PikoCountry *)item).entries];
        else [out addObject:item];
    }
    return [out componentsJoinedByString:@", "];
}
