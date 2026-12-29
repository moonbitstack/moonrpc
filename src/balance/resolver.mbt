// Open `NameResolver` contract with `static`, `dns`, `unix`, and `@moonsd` adapters.

///|
/// A resolved endpoint address with optional weight and metadata.
#derive(Eq, Debug)
pub(all) struct Endpoint {
  address : String
  weight : Int32
  metadata : Map[String, String]
}

///|
pub fn Endpoint::new(
  address : String,
  weight~ : Int32 = 100,
  metadata~ : Map[String, String] = {},
) -> Endpoint {
  { address, weight, metadata, }
}

///|
/// Open resolver trait for translating service targets (`dns:///`, `static:///`,
/// `unix:///`, or registry schemes) into concrete endpoint lists.
pub(open) trait NameResolver {
  fn scheme(Self) -> String
  fn resolve_target(Self, target : String) -> Array[Endpoint]
}

///|
/// Resolves `static:///addr1,addr2` directly from the target string.
pub struct StaticResolver {
  unit : Unit
}

///|
pub fn StaticResolver::new() -> StaticResolver {
  { unit: (), }
}

///|
pub impl NameResolver for StaticResolver with fn scheme(_self) {
  "static"
}

///|
pub impl NameResolver for StaticResolver with fn resolve_target(_self, target) {
  let clean = strip_scheme(target, "static:///")
  let out : Array[Endpoint] = []
  for part in clean.split(",") {
    let addr = part.trim().to_owned()
    if addr.length() > 0 {
      out.push(Endpoint::new(addr))
    }
  }
  out
}

///|
/// Resolves `unix:///path/to.sock` as a single Unix-domain endpoint.
pub struct UnixResolver {
  unit : Unit
}

///|
pub fn UnixResolver::new() -> UnixResolver {
  { unit: (), }
}

///|
pub impl NameResolver for UnixResolver with fn scheme(_self) {
  "unix"
}

///|
pub impl NameResolver for UnixResolver with fn resolve_target(_self, target) {
  let path = strip_scheme(target, "unix://")
  if path.length() == 0 {
    []
  } else {
    [Endpoint::new("unix://" + path)]
  }
}

///|
/// DNS resolver backed by an injectable lookup closure so core remains Sans-I/O.
pub struct DnsResolver {
  lookup : (String) -> Array[String]
}

///|
pub fn DnsResolver::new(lookup : (String) -> Array[String]) -> DnsResolver {
  { lookup, }
}

///|
pub impl NameResolver for DnsResolver with fn scheme(_self) {
  "dns"
}

///|
pub impl NameResolver for DnsResolver with fn resolve_target(self, target) {
  let host = strip_scheme(target, "dns:///")
  (self.lookup)(host).map(addr => Endpoint::new(addr))
}

///|
/// Convert a `@moonsd.Endpoint` into a `balance.Endpoint`.
pub fn endpoint_from_sd(ep : @moonsd.Endpoint) -> Endpoint {
  { address: ep.address(), weight: ep.weight, metadata: ep.metadata, }
}

///|
/// Adapter bridging `@moonsd.Discovery` / `@moonsd.View` snapshots into the
/// open `NameResolver` contract.
pub struct MoonsdResolver {
  view : @moonsd.View
}

///|
pub fn MoonsdResolver::new(view : @moonsd.View) -> MoonsdResolver {
  { view, }
}

///|
pub fn MoonsdResolver::apply_update(
  self : MoonsdResolver,
  update : @moonsd.Update,
) -> Bool {
  self.view.apply(update)
}

///|
pub impl NameResolver for MoonsdResolver with fn scheme(_self) {
  "moonsd"
}

///|
pub impl NameResolver for MoonsdResolver with fn resolve_target(self, _target) {
  self.view.endpoints().map(endpoint_from_sd)
}

///|
fn strip_scheme(target : String, prefix : String) -> String {
  if target.has_prefix(prefix) {
    target[prefix.length():].to_owned()
  } else {
    target
  }
}
