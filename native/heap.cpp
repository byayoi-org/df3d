// Scene compiler and read-only Vulkan heap sampling on the Godot device.
// No Vulkan instance, device, queue, allocation or window is created here.
#include "gdextension_interface.h"
#include <cstdio>
#include "scene_api.hpp"
#include <cstdint>
#include <cstring>
#include <vector>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#define EXPORT __declspec(dllexport)
#else
#include <dlfcn.h>
#define EXPORT __attribute__((visibility("default")))
#endif

namespace {
// The loader ABI for vkGetPhysicalDeviceMemoryProperties2 and its
// VK_EXT_memory_budget chain. The viewer does not require a Vulkan SDK.
using Handle = void *;
using Proc = void (*)();
using Resolve = Proc (*)(Handle, const char *);
struct Extension { char name[256]; uint32_t revision; };
struct MemoryType { uint32_t flags, heap; };
struct Heap { uint64_t size; uint32_t flags; };
struct Properties {
    uint32_t type = 1000059006;
    void *next = nullptr;
    uint32_t type_count;
    MemoryType types[32];
    uint32_t count;
    Heap heaps[16];
};
struct Budget {
    uint32_t type = 1000237000;
    void *next = nullptr;
    uint64_t budget[16], usage[16];
};
using Enumerate = int (*)(Handle, const char *, uint32_t *, Extension *);
using ReadHeaps = void (*)(Handle, Properties *);
struct Amounts { int32_t physical, budget, usage; }; // Vector3i, in MiB

struct Loader {
#ifdef _WIN32
    HMODULE module = GetModuleHandleW(L"vulkan-1.dll");
    Resolve resolve = module ? reinterpret_cast<Resolve>(GetProcAddress(module,"vkGetInstanceProcAddr")) : nullptr;
#else
    void *module = dlopen("libvulkan.so.1", RTLD_NOLOAD | RTLD_NOW);
    Resolve resolve = module ? reinterpret_cast<Resolve>(dlsym(module,"vkGetInstanceProcAddr")) : nullptr;
    ~Loader() { if (module) dlclose(module); }
#endif
    Handle last = nullptr;
    ReadHeaps read = nullptr;
    bool supported = false;

    Amounts sample(Handle instance, Handle physical) {
        if (!resolve || !instance || !physical) return {};
        if (physical != last) {
            last = physical;
            supported = false;
            read = reinterpret_cast<ReadHeaps>(resolve(instance,"vkGetPhysicalDeviceMemoryProperties2"));
            auto list = reinterpret_cast<Enumerate>(resolve(instance,"vkEnumerateDeviceExtensionProperties"));
            uint32_t count = 0;
            if (list && list(physical,nullptr,&count,nullptr)==0 && count) {
                std::vector<Extension> names(count);
                if (list(physical,nullptr,&count,names.data())==0) {
                    for (const auto &ext : names)
                        if (!std::strcmp(ext.name,"VK_EXT_memory_budget")) supported = true;
                }
            }
        }
        if (!read) return {};
        Properties properties{};
        Budget limits{};
        if (supported) properties.next = &limits;
        read(physical,&properties);
        // BAR-visible heaps can also be device local. Do not add them to
        // the heap backing the device's main allocations.
        int selected = -1;
        for (uint32_t i=0; i<properties.count; ++i) {
            auto &heap = properties.heaps[i];
            if ((heap.flags & 1) && (selected<0 || heap.size>properties.heaps[selected].size))
                selected = int(i);
        }
        if (selected<0) return {};
        return {int32_t(properties.heaps[selected].size>>20),
                int32_t(limits.budget[selected]>>20),int32_t(limits.usage[selected]>>20)};
    }
};

GDExtensionInterfaceGetProcAddress engine;
GDExtensionClassLibraryPtr library;
template<typename T> T api(const char *name) { return reinterpret_cast<T>(engine(name)); }
GDExtensionVariantFromTypeConstructorFunc make_vector;
GDExtensionTypeFromVariantConstructorFunc unpack_int;
GDExtensionInterfaceVariantGetType type_of;
void *class_name;

Amounts sample(int64_t instance, int64_t physical) {
    static Loader loader;
    return loader.sample(reinterpret_cast<Handle>(instance),reinterpret_cast<Handle>(physical));
}

void call(void *, void *, const GDExtensionConstVariantPtr *args, GDExtensionInt count,
          GDExtensionVariantPtr result, GDExtensionCallError *error) {
    *error = {};
    if (count!=2) {
        error->error = count<2 ? GDEXTENSION_CALL_ERROR_TOO_FEW_ARGUMENTS : GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS;
        error->expected = 2;
        return;
    }
    int64_t handles[2];
    for (int i=0;i<2;++i) {
        if (type_of(args[i])!=GDEXTENSION_VARIANT_TYPE_INT) {
            error->error = GDEXTENSION_CALL_ERROR_INVALID_ARGUMENT;
            error->argument = i;
            error->expected = GDEXTENSION_VARIANT_TYPE_INT;
            return;
        }
        unpack_int(&handles[i],const_cast<void *>(args[i]));
    }
    auto amounts = sample(handles[0],handles[1]);
    make_vector(result,&amounts);
}

void call_ptr(void *, void *, const GDExtensionConstTypePtr *args, GDExtensionTypePtr result) {
    auto amounts = sample(*static_cast<const int64_t *>(args[0]),*static_cast<const int64_t *>(args[1]));
    std::memcpy(result,&amounts,sizeof amounts);
}

#include "scene_bindings.inc"

void initialize(void *, GDExtensionInitializationLevel level) {
    if (level!=GDEXTENSION_INITIALIZATION_SCENE) return;
    make_vector = api<GDExtensionInterfaceGetVariantFromTypeConstructor>("get_variant_from_type_constructor")(GDEXTENSION_VARIANT_TYPE_VECTOR3I);
    unpack_int = api<GDExtensionInterfaceGetVariantToTypeConstructor>("get_variant_to_type_constructor")(GDEXTENSION_VARIANT_TYPE_INT);
    type_of = api<GDExtensionInterfaceVariantGetType>("variant_get_type");
    auto name = api<GDExtensionInterfaceStringNameNewWithLatin1Chars>("string_name_new_with_latin1_chars");
    void *base, *method, *instance, *physical, *empty;
    name(&class_name,"FortressHeap",false);
    name(&base,"Object",false);
    name(&method,"sample",false);
    name(&instance,"instance",false);
    name(&physical,"physical_device",false);
    name(&empty,"",false);
    GDExtensionClassCreationInfo6 info{};
    info.is_abstract = info.is_exposed = true;
    info.free_instance_func = [](void *,void *) {};
    api<GDExtensionInterfaceClassdbRegisterExtensionClass6>("classdb_register_extension_class6")(library,&class_name,&base,&info);
    void *blank = nullptr; // Default-constructed Godot String.
    GDExtensionPropertyInfo output{GDEXTENSION_VARIANT_TYPE_VECTOR3I,&empty,&empty,0,&blank,6};
    GDExtensionPropertyInfo inputs[] = {
        {GDEXTENSION_VARIANT_TYPE_INT,&instance,&empty,0,&blank,6},
        {GDEXTENSION_VARIANT_TYPE_INT,&physical,&empty,0,&blank,6}
    };
    GDExtensionClassMethodArgumentMetadata metadata[2]{};
    GDExtensionClassMethodInfo fn{};
    fn.name = &method;
    fn.call_func = call;
    fn.ptrcall_func = call_ptr;
    fn.method_flags = GDEXTENSION_METHOD_FLAG_NORMAL | GDEXTENSION_METHOD_FLAG_STATIC;
    fn.has_return_value = true;
    fn.return_value_info = &output;
    fn.argument_count = 2;
    fn.arguments_info = inputs;
    fn.arguments_metadata = metadata;
    api<GDExtensionInterfaceClassdbRegisterExtensionClassMethod>("classdb_register_extension_class_method")(library,&class_name,&fn);
    auto destroy = api<GDExtensionInterfaceVariantGetPtrDestructor>("variant_get_ptr_destructor")(GDEXTENSION_VARIANT_TYPE_STRING_NAME);
    for (auto ptr : {&base,&method,&instance,&physical,&empty}) destroy(ptr);
    binding::start();
}

void shutdown(void *, GDExtensionInitializationLevel level) {
    if (level!=GDEXTENSION_INITIALIZATION_SCENE) return;
    binding::stop();
    api<GDExtensionInterfaceClassdbUnregisterExtensionClass>("classdb_unregister_extension_class")(library,&class_name);
    api<GDExtensionInterfaceVariantGetPtrDestructor>("variant_get_ptr_destructor")(GDEXTENSION_VARIANT_TYPE_STRING_NAME)(&class_name);
}
}

extern "C" EXPORT GDExtensionBool fortress_heap_init(GDExtensionInterfaceGetProcAddress get,
        GDExtensionClassLibraryPtr handle, GDExtensionInitialization *init) {
    engine = get;
    library = handle;
    init->minimum_initialization_level = GDEXTENSION_INITIALIZATION_SCENE;
    init->initialize = initialize;
    init->deinitialize = shutdown;
    return true;
}
