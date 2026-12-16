// The Rust side of `extern module "rocksdb"` in native.agc, made by native-gen.
// Do not edit it: change the .agc and make it again.

#[allow(unused_imports)]
use ::agentica_native::{DecodeError, Decoder, Encoder, Env, Mode, Module, Raise, ResourceArc, Term, sys, types};

#[derive(Clone, Debug, PartialEq)]
#[allow(clippy::type_complexity, clippy::upper_case_acronyms, clippy::large_enum_variant, clippy::enum_variant_names)]
pub enum Write {
    Put(Vec<u8>, Vec<u8>),
    Delete(Vec<u8>),
}

impl<'a> Decoder<'a> for Write {
    fn type_name() -> String {
        "Write".to_string()
    }

    fn decode(term: Term<'a>) -> Result<Self, DecodeError> {
        match term.get_variant(0) {
            Some(0) => Ok(Write::Put(term.decode_payload::<Self, _>(0, "Put", 0)?, term.decode_payload::<Self, _>(0, "Put", 1)?)),
            Some(1) => Ok(Write::Delete(term.decode_payload::<Self, _>(0, "Delete", 0)?)),
            _ => Err(DecodeError::expected::<Self>()),
        }
    }
}

impl Encoder for Write {
    fn encode<'b>(&self, env: Env<'b>) -> Term<'b> {
        match self {
            Write::Put(p0, p1) => env.make_enum(0, 0, &[p0.encode(env), p1.encode(env)]),
            Write::Delete(p0) => env.make_enum(0, 1, &[p0.encode(env)]),
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
#[allow(clippy::type_complexity, clippy::upper_case_acronyms)]
pub struct Entry {
    pub key: Vec<u8>,
    pub value: Vec<u8>,
}

impl<'a> Decoder<'a> for Entry {
    fn type_name() -> String {
        "Entry".to_string()
    }

    fn decode(term: Term<'a>) -> Result<Self, DecodeError> {
        Ok(Entry {
            key: term.decode_field::<Self, _>(1, 0, "key")?,
            value: term.decode_field::<Self, _>(1, 1, "value")?,
        })
    }
}

impl Encoder for Entry {
    fn encode<'b>(&self, env: Env<'b>) -> Term<'b> {
        env.make_struct(1, &[self.key.encode(env), self.value.encode(env)])
    }
}

/// The functions of `extern module "rocksdb"`, which the module implements. A method fails
/// its call with `Err(Raise)`; an Agentica `Result` is the value inside `Ok`.
#[allow(clippy::type_complexity, clippy::too_many_arguments, clippy::needless_lifetimes)]
pub trait RocksdbNative {
    type Db: Send + Sync + 'static;
    fn open(env: Env<'_>, path: String) -> Result<Result<ResourceArc<Self::Db>, String>, Raise>;
    fn close(env: Env<'_>, db: ResourceArc<Self::Db>) -> Result<Result<(), String>, Raise>;
    fn get(env: Env<'_>, db: ResourceArc<Self::Db>, key: Vec<u8>) -> Result<Result<Option<Vec<u8>>, String>, Raise>;
    fn write(env: Env<'_>, db: ResourceArc<Self::Db>, writes: Vec<Write>, sync: bool) -> Result<Result<(), String>, Raise>;
    fn scan(env: Env<'_>, db: ResourceArc<Self::Db>, prefix: Vec<u8>, after: Option<Vec<u8>>, limit: i64) -> Result<Result<Vec<Entry>, String>, Raise>;
    fn checkpoint(env: Env<'_>, db: ResourceArc<Self::Db>, path: String) -> Result<Result<(), String>, Raise>;
}

unsafe extern "C" fn native_open<I: RocksdbNative>(
    env: *mut sys::an_env,
    argc: core::ffi::c_int,
    argv: *const sys::an_term,
) -> sys::an_term {
    // SAFETY: the VM calls it through the table of `module`, with its own env and arguments, in the
    // row's mode.
    unsafe {
        ::agentica_native::call(env, argc, argv, Mode::Dirty, types(), |env, args| {
            Ok(I::open(env, args.decode(0)?)?.encode(env))
        })
    }
}

unsafe extern "C" fn native_close<I: RocksdbNative>(
    env: *mut sys::an_env,
    argc: core::ffi::c_int,
    argv: *const sys::an_term,
) -> sys::an_term {
    // SAFETY: the VM calls it through the table of `module`, with its own env and arguments, in the
    // row's mode.
    unsafe {
        ::agentica_native::call(env, argc, argv, Mode::Dirty, types(), |env, args| {
            Ok(I::close(env, args.decode(0)?)?.encode(env))
        })
    }
}

unsafe extern "C" fn native_get<I: RocksdbNative>(
    env: *mut sys::an_env,
    argc: core::ffi::c_int,
    argv: *const sys::an_term,
) -> sys::an_term {
    // SAFETY: the VM calls it through the table of `module`, with its own env and arguments, in the
    // row's mode.
    unsafe {
        ::agentica_native::call(env, argc, argv, Mode::Dirty, types(), |env, args| {
            Ok(I::get(env, args.decode(0)?, args.decode(1)?)?.encode(env))
        })
    }
}

unsafe extern "C" fn native_write<I: RocksdbNative>(
    env: *mut sys::an_env,
    argc: core::ffi::c_int,
    argv: *const sys::an_term,
) -> sys::an_term {
    // SAFETY: the VM calls it through the table of `module`, with its own env and arguments, in the
    // row's mode.
    unsafe {
        ::agentica_native::call(env, argc, argv, Mode::Dirty, types(), |env, args| {
            Ok(I::write(env, args.decode(0)?, args.decode(1)?, args.decode(2)?)?.encode(env))
        })
    }
}

unsafe extern "C" fn native_scan<I: RocksdbNative>(
    env: *mut sys::an_env,
    argc: core::ffi::c_int,
    argv: *const sys::an_term,
) -> sys::an_term {
    // SAFETY: the VM calls it through the table of `module`, with its own env and arguments, in the
    // row's mode.
    unsafe {
        ::agentica_native::call(env, argc, argv, Mode::Dirty, types(), |env, args| {
            Ok(I::scan(env, args.decode(0)?, args.decode(1)?, args.decode(2)?, args.decode(3)?)?.encode(env))
        })
    }
}

unsafe extern "C" fn native_checkpoint<I: RocksdbNative>(
    env: *mut sys::an_env,
    argc: core::ffi::c_int,
    argv: *const sys::an_term,
) -> sys::an_term {
    // SAFETY: the VM calls it through the table of `module`, with its own env and arguments, in the
    // row's mode.
    unsafe {
        ::agentica_native::call(env, argc, argv, Mode::Dirty, types(), |env, args| {
            Ok(I::checkpoint(env, args.decode(0)?, args.decode(1)?)?.encode(env))
        })
    }
}

/// The tables of the module: `agentica_native::export!(module::<Impl>());` with `Impl` the type that implements
/// `RocksdbNative`.
pub fn module<I: RocksdbNative>() -> Module {
    Module::new("rocksdb")
        .function("open", "(String) -> Result[Db]", native_open::<I>, Mode::Dirty)
        .function("close", "(Db) -> Result[Void]", native_close::<I>, Mode::Dirty)
        .function("get", "(Db, Bytes) -> Result[Optional[Bytes]]", native_get::<I>, Mode::Dirty)
        .function("write", "(Db, List[Write], Bool) -> Result[Void]", native_write::<I>, Mode::Dirty)
        .function("scan", "(Db, Bytes, Optional[Bytes], Int) -> Result[List[Entry]]", native_scan::<I>, Mode::Dirty)
        .function("checkpoint", "(Db, String) -> Result[Void]", native_checkpoint::<I>, Mode::Dirty)
        .enum_type("Write", "Put(Bytes, Bytes) | Delete(Bytes)")
        .struct_type("Entry", "key: Bytes, value: Bytes")
        .resource::<I::Db>("Db")
}
