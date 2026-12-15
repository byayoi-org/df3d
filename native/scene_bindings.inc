// The C ABI bridge owns no engine objects. Only plain input bytes and
// shared immutable snapshots cross the worker boundary.
namespace binding {
constexpr auto bytes=GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY;
constexpr auto integer=GDEXTENSION_VARIANT_TYPE_INT;
void *scene_name,*size_name,*resize_name;
struct alignas(8) Storage { uint8_t data[64]; };
GDExtensionInterfaceVariantCall invoke;
GDExtensionInterfaceVariantDestroy destroy;
GDExtensionInterfacePackedByteArrayOperatorIndex writable;
GDExtensionInterfacePackedByteArrayOperatorIndexConst readable;
GDExtensionTypeFromVariantConstructorFunc unpack;
GDExtensionVariantFromTypeConstructorFunc pack,number;
GDExtensionPtrDestructor release;

void run(void *method,void *,const GDExtensionConstVariantPtr *args,GDExtensionInt count,
         GDExtensionVariantPtr result,GDExtensionCallError *error) {
    *error={};
    if (count!=1||type_of(args[0])!=bytes) {
        error->error=count==1?GDEXTENSION_CALL_ERROR_INVALID_ARGUMENT:
                     count?GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS:GDEXTENSION_CALL_ERROR_TOO_FEW_ARGUMENTS;
        error->expected=count==1?int(bytes):1;
        return;
    }
    Storage array,tmp;
    auto input=const_cast<void *>(args[0]);
    invoke(input,&size_name,nullptr,0,&tmp,error);
    int64_t length=0;
    unpack_int(&length,&tmp);
    destroy(&tmp);
    unpack(&array,input);
    scene::Buffer response;
    try {
        auto fn=static_cast<scene::Method *>(method)->fn;
        response=(scene::world.*fn)(scene::Input(length?readable(&array,0):nullptr,size_t(length)));
    } catch (const std::exception &e) {
        std::fprintf(stderr,"Fortress scene: %s\n",e.what());
        response={255};
    }
    release(&array);
    api<GDExtensionInterfaceVariantConstruct>("variant_construct")(bytes,result,nullptr,0,error);
    if (response.empty()) return;
    Storage amount;
    int64_t n=response.size();
    number(&amount,&n);
    const void *parameters[]={&amount};
    invoke(result,&resize_name,parameters,1,&tmp,error);
    int64_t failed=0;
    unpack_int(&failed,&tmp);
    destroy(&tmp); destroy(&amount);
    if (failed) return;
    // Unpack, drop the second reference, then mutate the unique array.
    unpack(&array,result);
    destroy(result);
    std::memcpy(writable(&array,0),response.data(),response.size());
    pack(result,&array);
    release(&array);
}
void ptr(void *method,void *instance,const GDExtensionConstTypePtr *args,GDExtensionTypePtr result) {
    Storage in,out;
    pack(&in,const_cast<void *>(args[0]));
    const void *parameters[]={&in};
    GDExtensionCallError error{};
    run(method,instance,parameters,1,&out,&error);
    release(result);
    unpack(result,&out);
    destroy(&in); destroy(&out);
}

void start() {
    auto name=api<GDExtensionInterfaceStringNameNewWithLatin1Chars>("string_name_new_with_latin1_chars");
    auto from=api<GDExtensionInterfaceGetVariantFromTypeConstructor>("get_variant_from_type_constructor");
    auto destructor=api<GDExtensionInterfaceVariantGetPtrDestructor>("variant_get_ptr_destructor");
    auto drop=destructor(GDEXTENSION_VARIANT_TYPE_STRING_NAME);
    invoke=api<GDExtensionInterfaceVariantCall>("variant_call");
    destroy=api<GDExtensionInterfaceVariantDestroy>("variant_destroy");
    pack=from(bytes); number=from(integer);
    release=destructor(bytes);
    unpack=api<GDExtensionInterfaceGetVariantToTypeConstructor>("get_variant_to_type_constructor")(bytes);
    writable=api<GDExtensionInterfacePackedByteArrayOperatorIndex>("packed_byte_array_operator_index");
    readable=api<GDExtensionInterfacePackedByteArrayOperatorIndexConst>("packed_byte_array_operator_index_const");
    name(&scene_name,"FortressScene",false);
    name(&size_name,"size",false);
    name(&resize_name,"resize",false);
    void *base,*empty,*payload,*blank=nullptr;
    name(&base,"Object",false);
    name(&empty,"",false);
    name(&payload,"payload",false);
    GDExtensionClassCreationInfo6 info{};
    info.is_abstract=info.is_exposed=true;
    info.free_instance_func=[](void *,void *) {};
    api<GDExtensionInterfaceClassdbRegisterExtensionClass6>("classdb_register_extension_class6")(library,&scene_name,&base,&info);
    GDExtensionPropertyInfo input{bytes,&payload,&empty,0,&blank,6},output{bytes,&empty,&empty,0,&blank,6};
    GDExtensionClassMethodArgumentMetadata metadata{};
    for (auto &method:scene::methods) {
        void *id;
        name(&id,method.name,false);
        GDExtensionClassMethodInfo fn{};
        fn.name=&id; fn.method_userdata=&method;
        fn.call_func=run; fn.ptrcall_func=ptr;
        fn.method_flags=GDEXTENSION_METHOD_FLAG_NORMAL|GDEXTENSION_METHOD_FLAG_STATIC;
        fn.has_return_value=true;
        fn.return_value_info=&output;
        fn.argument_count=1;
        fn.arguments_info=&input;
        fn.arguments_metadata=&metadata;
        api<GDExtensionInterfaceClassdbRegisterExtensionClassMethod>("classdb_register_extension_class_method")(library,&scene_name,&fn);
        drop(&id);
    }
    drop(&base); drop(&empty); drop(&payload);
}
void stop() {
    scene::world.close({});
    api<GDExtensionInterfaceClassdbUnregisterExtensionClass>("classdb_unregister_extension_class")(library,&scene_name);
    auto drop=api<GDExtensionInterfaceVariantGetPtrDestructor>("variant_get_ptr_destructor")(GDEXTENSION_VARIANT_TYPE_STRING_NAME);
    drop(&scene_name); drop(&size_name); drop(&resize_name);
}
}
