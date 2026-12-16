#import <objc/runtime.h>

// Cheaper hooks at launch. Each %hook method is installed by a function Logos writes into the file (its internal
// generator), which ends in method_setImplementation. That call is not told the class, so the runtime walks every
// class loaded in the app to drop the old method from their caches (objc4, flushCaches(Nil)), once per hook and
// before Spotify's own code starts. class_replaceMethod puts the same method in place and walks only the class and
// its subclasses. Logos calls the class `_class`; anywhere else that name is the Nil below and the call is as it was.
static Class const _class __attribute__((unused)) = Nil;

static inline IMP SGSetImplementation(Class cls, Method method, IMP imp) {
    if (!cls) return method_setImplementation(method, imp);
    return class_replaceMethod(cls, method_getName(method), imp, method_getTypeEncoding(method));
}
#define method_setImplementation(method, imp) SGSetImplementation(_class, (method), (imp))
