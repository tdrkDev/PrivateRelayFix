#import <Foundation/Foundation.h>
#import <dlfcn.h>
int main(int argc,char**argv){@autoreleasepool{
 if(argc<2) return 2;
 dlopen("/System/Library/PrivateFrameworks/NetworkServiceProxy.framework/Versions/A/NetworkServiceProxy",RTLD_NOW);
 NSData*d=[NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];
 Class C=NSClassFromString(@"NSPPrivacyProxyConfiguration");
 id cfg=[[C alloc] initWithData:d];
 typedef unsigned long(*UFN)(id,SEL); typedef id(*OFN)(id,SEL,unsigned long);
 UFN cnt=(UFN)[cfg methodForSelector:@selector(policyTierMapsCount)];
 OFN at=(OFN)[cfg methodForSelector:@selector(policyTierMapAtIndex:)];
 unsigned long n=cnt(cfg,@selector(policyTierMapsCount)), total=0;
 for(unsigned long i=0;i<n;i++){
   id m=at(cfg,@selector(policyTierMapAtIndex:),i);
   if([(id)[m valueForKey:@"tier"] integerValue]!=2) continue;
   id p=[m valueForKey:@"policy"];
   if(p && [p respondsToSelector:@selector(conditionsCount)])
     total+=(unsigned long)((UFN)[p methodForSelector:@selector(conditionsCount)])(p,@selector(conditionsCount));
 }
 printf("%lu\n",total);
}return 0;}
