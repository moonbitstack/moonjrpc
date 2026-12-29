///|
/// OpenRPC 1.3 service metadata (`info` object).
#derive(Eq, Debug)
pub(all) struct ServiceInfo {
  title : String
  version : String
  description : String?
}

///|
/// Construct OpenRPC `ServiceInfo` metadata.
pub fn ServiceInfo::new(
  title : String,
  version : String,
  description? : String,
) -> ServiceInfo {
  { title, version, description, }
}

///|
pub impl ToJson for ServiceInfo with fn to_json(self) {
  let out : Map[String, Json] = {
    "title": Json::string(self.title),
    "version": Json::string(self.version),
  }
  if self.description is Some(desc) {
    out["description"] = Json::string(desc)
  }
  Json(out)
}

///|
/// OpenRPC 1.3 error descriptor.
#derive(Eq, Debug)
pub(all) struct ErrorSpec {
  code : Int32
  message : String
  data : Json?
}

///|
/// Construct an OpenRPC `ErrorSpec` descriptor.
pub fn ErrorSpec::new(
  code : Int32,
  message : String,
  data? : Json,
) -> ErrorSpec {
  { code, message, data, }
}

///|
pub impl ToJson for ErrorSpec with fn to_json(self) {
  let out : Map[String, Json] = {
    "code": Json::number(self.code.to_double()),
    "message": Json::string(self.message),
  }
  if self.data is Some(d) {
    out["data"] = d
  }
  Json(out)
}

///|
/// OpenRPC 1.3 method descriptor.
#derive(Eq, Debug)
pub(all) struct MethodSpec {
  name : String
  summary : String?
  params : Array[(String, Json)]
  result : Json?
  errors : Array[ErrorSpec]
}

///|
/// Construct an OpenRPC `MethodSpec` descriptor.
pub fn MethodSpec::new(
  name : String,
  summary? : String,
  params~ : Array[(String, Json)] = [],
  result? : Json,
  errors~ : Array[ErrorSpec] = [],
) -> MethodSpec {
  { name, summary, params, result, errors, }
}

///|
pub impl ToJson for MethodSpec with fn to_json(self) {
  let param_list : Array[Json] = []
  for entry in self.params {
    let (pname, schema) = entry
    let p : Map[String, Json] = {
      "name": Json::string(pname),
      "schema": schema,
    }
    param_list.push(Json(p))
  }
  let out : Map[String, Json] = {
    "name": Json::string(self.name),
    "params": Json::array(param_list),
  }
  if self.summary is Some(s) {
    out["summary"] = Json::string(s)
  }
  if self.result is Some(res) {
    let r : Map[String, Json] = {
      "name": Json::string("result"),
      "schema": res,
    }
    out["result"] = Json(r)
  }
  if !self.errors.is_empty() {
    out["errors"] = Json::array(self.errors.map(fn(e) { e.to_json() }))
  }
  Json(out)
}

///|
/// OpenRPC 1.3 service discovery document returned by `rpc.discover`.
#derive(Eq, Debug)
pub(all) struct ServiceDoc {
  openrpc : String
  info : ServiceInfo
  methods : Array[MethodSpec]
}

///|
/// Construct an OpenRPC 1.3 `ServiceDoc`.
pub fn ServiceDoc::new(
  info : ServiceInfo,
  methods~ : Array[MethodSpec] = [],
  openrpc~ : String = "1.3.2",
) -> ServiceDoc {
  { openrpc, info, methods, }
}

///|
pub impl ToJson for ServiceDoc with fn to_json(self) {
  Json({
    "openrpc": Json::string(self.openrpc),
    "info": self.info.to_json(),
    "methods": Json::array(self.methods.map(fn(m) { m.to_json() })),
  })
}

///|
/// Build an OpenRPC 1.3 `ServiceDoc` describing every registered method on this router.
pub fn Router::describe(
  self : Router,
  info : ServiceInfo,
  specs~ : Map[String, MethodSpec] = {},
) -> ServiceDoc {
  let methods : Array[MethodSpec] = []
  for name in self.call_names() {
    match specs.get(name) {
      Some(spec) => methods.push(spec)
      None => methods.push(MethodSpec::new(name))
    }
  }
  ServiceDoc::new(info, methods~)
}

///|
/// Register the standard OpenRPC 1.3 `rpc.discover` introspection method on this router.
pub fn Router::with_openrpc_discover(
  self : Router,
  info : ServiceInfo,
  specs~ : Map[String, MethodSpec] = {},
) -> Unit {
  let self_ref = self
  self.call("rpc.discover", fn(_ctx, _params) {
    self_ref.describe(info, specs~).to_json()
  })
}

///|
/// Compile-time `#jrpc.method` / `#jrpc.client` stub specification metadata.
/// Consumed by external codegen (e.g. `moonast`) or `render_stub` to emit readable
/// `.g.mbt` client stubs with zero runtime reflection.
#derive(Eq, Debug)
pub(all) struct StubSpec {
  fn_name : String
  rpc_name : String
  param_type : String
  result_type : String
  is_notice : Bool
}

///|
/// Construct a `StubSpec` entry for `#jrpc.*` client stub generation.
pub fn StubSpec::new(
  fn_name : String,
  rpc_name : String,
  param_type~ : String = "Json",
  result_type~ : String = "Json",
  is_notice~ : Bool = false,
) -> StubSpec {
  { fn_name, rpc_name, param_type, result_type, is_notice, }
}

///|
/// Render a readable `.g.mbt` client stub module for the given `StubSpec` list.
pub fn render_stub(client_name : String, specs : Array[StubSpec]) -> String {
  let buf = StringBuilder()
  buf.write_string("///|\n")
  buf.write_string("/// Generated JSON-RPC client stub for `\{client_name}`.\n")
  for spec in specs {
    buf.write_string("///|\n")
    if spec.is_notice {
      buf.write_string(
        "pub async fn \{client_name}_\{spec.fn_name}(send : async (String, Json?) -> Unit, params : \{spec.param_type}) -> Unit {\n",
      )
      buf.write_string("  send(\"\{spec.rpc_name}\", Some(params.to_json()))\n")
      buf.write_string("}\n")
    } else {
      buf.write_string(
        "pub async fn \{client_name}_\{spec.fn_name}(call : async (String, Json?) -> Json, params : \{spec.param_type}) -> \{spec.result_type} {\n",
      )
      buf.write_string(
        "  let raw = call(\"\{spec.rpc_name}\", Some(params.to_json()))\n",
      )
      buf.write_string("  @json.from_json(raw)\n")
      buf.write_string("}\n")
    }
  }
  buf.to_string()
}

///|
pub extend ServiceInfo with Eq::{not_equal, equal}

///|
pub extend ServiceInfo with Debug::{to_repr}

///|
pub extend ServiceInfo with ToJson::{to_json}

///|
pub extend ErrorSpec with Eq::{not_equal, equal}

///|
pub extend ErrorSpec with Debug::{to_repr}

///|
pub extend ErrorSpec with ToJson::{to_json}

///|
pub extend MethodSpec with Eq::{not_equal, equal}

///|
pub extend MethodSpec with Debug::{to_repr}

///|
pub extend MethodSpec with ToJson::{to_json}

///|
pub extend ServiceDoc with Eq::{not_equal, equal}

///|
pub extend ServiceDoc with Debug::{to_repr}

///|
pub extend ServiceDoc with ToJson::{to_json}

///|
pub extend StubSpec with Eq::{not_equal, equal}

///|
pub extend StubSpec with Debug::{to_repr}
