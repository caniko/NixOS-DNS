{ lib, utils }:
let
  normalizeName = name: if name == "@" then "" else name;

  normalizeType = lib.toUpper;

  toRecordType = normalizeType;

  ensureTrailingDot = value: if lib.hasSuffix "." value then value else "${value}.";

  stripZone = zone: name: if name == zone then "" else lib.removeSuffix ".${zone}" name;

  tokenToEnvName =
    token: if token.type == "file" && token ? envName then token.envName else "CLOUDFLARE_API_TOKEN";

  tokenToValue =
    token:
    if token.type == "env" then
      "env/${token.name}"
    else if token.type == "literal" then
      token.value
    else if token.type == "file" then
      "env/${tokenToEnvName token}"
    else
      throw "unsupported Cloudflare token type '${token.type}'";

  # Keep this small YAML emitter local instead of pkgs.formats.yaml so
  # renderZoneYaml can inject per-record "# comment" lines into zone files.
  scalarToYaml =
    value:
    if value == null then
      "null"
    else if builtins.isBool value then
      lib.boolToString value
    else if builtins.isInt value then
      builtins.toString value
    else
      builtins.toJSON value;

  hasNestedValue = value: builtins.isAttrs value || builtins.isList value;

  yamlLines =
    indent: value:
    let
      spaces = lib.concatStrings (lib.replicate indent " ");
    in
    if builtins.isAttrs value then
      lib.flatten (
        lib.mapAttrsToList (
          name: child:
          if hasNestedValue child then
            [ "${spaces}${scalarToYaml name}:" ] ++ yamlLines (indent + 2) child
          else
            [ "${spaces}${scalarToYaml name}: ${scalarToYaml child}" ]
        ) value
      )
    else if builtins.isList value then
      lib.flatten (
        builtins.map (
          child:
          if hasNestedValue child then
            [ "${spaces}-" ] ++ yamlLines (indent + 2) child
          else
            [ "${spaces}- ${scalarToYaml child}" ]
        ) value
      )
    else
      [ "${spaces}${scalarToYaml value}" ];

  toYaml = value: "${lib.concatLines (yamlLines 0 value)}";

  mkRecordEntry =
    recordType: record:
    let
      type = toRecordType recordType;
      base = utils.octodns.recordMetadata record // {
        inherit type;
      };
      values =
        if recordType == "mx" then
          {
            values = builtins.map (value: {
              exchange = ensureTrailingDot value.exchange;
              inherit (value) preference;
            }) record.data;
          }
        else if recordType == "srv" then
          {
            values = builtins.map (
              value:
              value
              // {
                target = ensureTrailingDot value.target;
              }
            ) record.data;
          }
        else if recordType == "uri" then
          { values = record.data; }
        else if recordType == "caa" then
          { values = record.data; }
        else if recordType == "tlsa" then
          { values = record.data; }
        else if recordType == "sshfp" then
          { values = record.data; }
        else if recordType == "ns" then
          { values = builtins.map ensureTrailingDot record.data; }
        else if recordType == "dname" then
          # octodns-cloudflare does not manage DNAME records; Cloudflare zones
          # should exclude them or omit DNAME from manageRecordTypes.
          (
            if builtins.length record.data == 1 then
              { value = ensureTrailingDot (builtins.head record.data); }
            else
              { values = builtins.map ensureTrailingDot record.data; }
          )
        else if recordType == "alias" then
          (
            if builtins.length record.data == 1 then
              { value = ensureTrailingDot (builtins.head record.data); }
            else
              { values = builtins.map ensureTrailingDot record.data; }
          )
        else if builtins.length record.data == 1 then
          { value = builtins.head record.data; }
        else
          { values = record.data; };
    in
    base // values;

  mkRecordComments =
    records:
    lib.unique (
      builtins.filter (value: value != null) (
        lib.mapAttrsToList (_: record: record.comment or null) records
      )
    );

  mkZoneRecords =
    zone: entries:
    lib.filterAttrs (_: records: records != [ ]) (
      lib.mapAttrs' (
        fqdn: records:
        let
          relativeName = stripZone zone fqdn;
          managedRecords = lib.filterAttrs (
            recordType: _: recordType != "soa" && !(relativeName == "" && recordType == "ns")
          ) records;
        in
        lib.nameValuePair relativeName (
          lib.mapAttrsToList (recordType: record: mkRecordEntry recordType record) managedRecords
        )
      ) entries
    );

  mkZoneComments =
    zone: entries:
    lib.filterAttrs (_: comments: comments != [ ]) (
      lib.mapAttrs' (
        fqdn: records:
        let
          relativeName = stripZone zone fqdn;
          managedRecords = lib.filterAttrs (
            recordType: _: recordType != "soa" && !(relativeName == "" && recordType == "ns")
          ) records;
        in
        lib.nameValuePair relativeName (mkRecordComments managedRecords)
      ) entries
    );

  zoneYamlLines =
    zoneRecords: zoneComments:
    lib.flatten (
      lib.mapAttrsToList (
        name: records:
        let
          comments = zoneComments.${name} or [ ];
        in
        (builtins.map (comment: "# ${comment}") comments)
        ++ [ "${scalarToYaml name}:" ]
        ++ yamlLines 2 records
      ) zoneRecords
    );

  defaultZoneSettings = {
    mode = "lenient";
    manageRecordTypes = null;
    excludeRecords = [ ];
    processors = [ ];
  };

  normalizeZoneSettings = settings: defaultZoneSettings // settings;

  zoneName = zone: if lib.hasSuffix "." zone then zone else "${zone}.";

  mkExcludeProcessorName =
    zone: record:
    let
      type = normalizeType record.type;
      safeZone = lib.replaceStrings [ "." "*" "_" ] [ "-" "wildcard" "-" ] zone;
      safeName = lib.replaceStrings [ "." "*" "_" ] [ "-" "wildcard" "-" ] record.name;
      hash = lib.substring 0 8 (builtins.hashString "sha256" "${zone}|${type}|${record.name}");
    in
    "exclude-${safeZone}-${lib.toLower type}-${safeName}-${hash}";

  mkExcludeProcessor =
    zone: record:
    lib.nameValuePair (mkExcludeProcessorName zone record) {
      class = "octodns.processor.filter.NameRejectlistFilter";
      rejectlist = [ record.name ];
      include_target = true;
    };
in
{
  inherit
    normalizeName
    normalizeType
    ;

  /*
    Render a Cloudflare provider token shape into the octoDNS provider value.

    Type:
      utils.cloudflare.renderToken :: Attr -> String
  */
  renderToken = tokenToValue;

  /*
    Build the octodns-cloudflare provider config.

    Type:
      utils.cloudflare.mkProviderConfig :: { token :: Attr, extraSettings :: Attr } -> Attr
  */
  mkProviderConfig =
    {
      token,
      extraSettings ? { },
    }:
    {
      class = "octodns_cloudflare.CloudflareProvider";
      token = tokenToValue token;
    }
    // lib.optionalAttrs (token.type == "literal") {
      _comment_ = "Literal Cloudflare tokens are unsafe for committed configs; prefer env or file tokens.";
    }
    // extraSettings;

  /*
    Convert a NixOS-DNS zone into octoDNS YAML-provider record attributes.

    Type:
      utils.cloudflare.mkZoneRecords :: String -> Attr -> Attr
  */
  inherit mkZoneRecords mkZoneComments;

  /*
    Render one octoDNS YAML-provider zone file with optional record comments.

    Type:
      utils.cloudflare.renderZoneYaml :: Attr -> Attr -> String
  */
  renderZoneYaml =
    zoneRecords: zoneComments: "${lib.concatLines (zoneYamlLines zoneRecords zoneComments)}";

  /*
    Build all octoDNS config attributes needed for Cloudflare.

    Type:
      utils.cloudflare.makeConfigAttrs :: Attr -> Attr
  */
  makeConfigAttrs =
    {
      dnsConfig,
      token,
      zones ? null,
      extraProviderSettings ? { },
      extraGlobalConfig ? { },
    }:
    let
      zoneSettings = lib.mapAttrs (
        zone: _: normalizeZoneSettings (if zones == null then { } else zones.${zone} or { })
      ) dnsConfig;

      zoneRecords = lib.mapAttrs mkZoneRecords dnsConfig;
      zoneComments = lib.mapAttrs mkZoneComments dnsConfig;

      allowlistProcessors = lib.filterAttrs (_: value: value != null) (
        lib.mapAttrs' (
          zone: settings:
          lib.nameValuePair "manage-types-${lib.removeSuffix "." (zoneName zone)}" (
            if settings.manageRecordTypes == null then
              null
            else
              {
                class = "octodns.processor.filter.TypeAllowlistFilter";
                allowlist = settings.manageRecordTypes;
                include_target = true;
              }
          )
        ) zoneSettings
      );

      excludeProcessors = builtins.listToAttrs (
        lib.flatten (
          lib.mapAttrsToList (
            zone: settings: builtins.map (record: mkExcludeProcessor zone record) settings.excludeRecords
          ) zoneSettings
        )
      );

      processors = {
        ignore-root-ns = {
          class = "octodns.processor.filter.IgnoreRootNsFilter";
        };
      }
      // allowlistProcessors
      // excludeProcessors;

      zoneAttrs = lib.mapAttrs' (
        zone: settings:
        let
          zn = zoneName zone;
          manageTypesName = "manage-types-${lib.removeSuffix "." zn}";
          excludeProcessorNames = builtins.map (
            record: mkExcludeProcessorName zone record
          ) settings.excludeRecords;
          processorsForZone = [
            "ignore-root-ns"
          ]
          ++ lib.optional (settings.manageRecordTypes != null) manageTypesName
          ++ excludeProcessorNames
          ++ settings.processors;
        in
        lib.nameValuePair zn {
          lenient = settings.mode == "lenient";
          sources = [ "config" ];
          processors = processorsForZone;
          targets = [ "cloudflare" ];
        }
      ) zoneSettings;

      configAttrs = lib.recursiveUpdate {
        manager = {
          include_meta = false;
        };
        providers = {
          config = {
            class = "octodns.provider.yaml.YamlProvider";
            directory = null;
            default_ttl = 3600;
            enforce_order = true;
            escaped_semicolons = false;
            supports_root_ns = false;
          };
          cloudflare = utils.cloudflare.mkProviderConfig {
            inherit token;
            extraSettings = extraProviderSettings // {
              min_ttl = extraProviderSettings.min_ttl or 1;
            };
          };
        };
        inherit processors;
        zones = zoneAttrs;
      } extraGlobalConfig;
    in
    {
      inherit
        configAttrs
        zoneRecords
        zoneComments
        ;
      fileToken =
        if token.type == "file" then
          {
            envName = tokenToEnvName token;
            inherit (token) path;
          }
        else
          null;
    };

  inherit toYaml;
}
