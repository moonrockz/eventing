///|
/// Build using the released shared host and Eventing's fence providers.
async fn build(
  root : String,
  config : String,
  out : String,
  mode~ : @policy.BuildMode = Preview,
) -> Array[@model.Problem] {
  check_source_policy(root, config, mode)
  let settings = @host.configuration(config)
  let warnings = @host.build(
    root,
    config,
    out,
    providers=@providers.registry(),
    main_build=mode is Main,
  )
  finish_api_links(out, @policy.BasePath(settings.base_path))
  let problems = @host.check(out, settings.base_path)
  guard problems.is_empty() else { raise @model.Invalid(problems) }
  warnings
}
