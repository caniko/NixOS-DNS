{
  self,
  lib,
  utils,
}:
let
  minimalDnsConfig = {
    "example.com" = {
      "example.com" = {
        a = {
          data = [ "198.51.100.42" ];
          ttl = 300;
          proxied = true;
          ttlAuto = true;
          comment = "Public web entry";
        };
      };
    };
  };

  richDnsConfig = {
    "example.net" = {
      "example.net" = {
        mx = {
          data = [
            {
              exchange = "mail.example.net";
              preference = 10;
            }
          ];
          ttl = 3600;
        };
      };
      "mail._domainkey.example.net" = {
        txt = {
          data = [ "v=DKIM1; p=abc123" ];
          ttl = 3600;
        };
      };
      "_443._tcp.example.net" = {
        tlsa = {
          data = [
            {
              usage = 3;
              selector = 1;
              matchingType = 1;
              certificateAssociationData = "9c4b5e3816504bdf4cbcfcc5c1b41ac18f2def723ec0d8299543e6d06471e610";
            }
          ];
          ttl = 3600;
        };
      };
    };
  };

  excludeDnsConfig = {
    "example.org" = {
      "dyn.example.org" = {
        a = {
          data = [ "203.0.113.17" ];
          ttl = 300;
        };
      };
    };
  };

  aliasDnsConfig = {
    "example.com" = {
      "example.com" = {
        alias = {
          data = [ "target.example.com" ];
          ttl = 3600;
        };
      };
      "multi.example.com" = {
        alias = {
          data = [
            "a.example.com"
            "b.example.com."
          ];
          ttl = 3600;
        };
      };
    };
  };

  dnameDnsConfig = {
    "example.com" = {
      "branch.example.com" = {
        dname = {
          data = [ "target.example.net" ];
          ttl = 3600;
        };
      };
    };
  };
in
{
  testProviderEnvToken = {
    expr = utils.cloudflare.mkProviderConfig {
      token = {
        type = "env";
        name = "CLOUDFLARE_API_TOKEN";
      };
    };
    expected = {
      class = "octodns_cloudflare.CloudflareProvider";
      token = "env/CLOUDFLARE_API_TOKEN";
    };
  };

  testProviderLiteralToken = {
    expr = utils.cloudflare.mkProviderConfig {
      token = {
        type = "literal";
        value = "unsafe-token";
      };
    };
    expected = {
      class = "octodns_cloudflare.CloudflareProvider";
      token = "unsafe-token";
      _comment_ = "Literal Cloudflare tokens are unsafe for committed configs; prefer env or file tokens.";
    };
  };

  testMinimalZoneRecords = {
    expr = utils.cloudflare.mkZoneRecords "example.com" minimalDnsConfig."example.com";
    expected = {
      "" = [
        {
          type = "A";
          value = "198.51.100.42";
          octodns.cloudflare = {
            proxied = true;
            auto-ttl = true;
            comment = "Public web entry";
          };
        }
      ];
    };
  };

  testMinimalZoneYamlHasCommentAndProxied = {
    expr = utils.cloudflare.renderZoneYaml (utils.cloudflare.mkZoneRecords "example.com"
      minimalDnsConfig."example.com"
    ) (utils.cloudflare.mkZoneComments "example.com" minimalDnsConfig."example.com");
    expected = ''
      # Public web entry
      "":
        -
          "octodns":
            "cloudflare":
              "auto-ttl": true
              "comment": "Public web entry"
              "proxied": true
          "type": "A"
          "value": "198.51.100.42"
    '';
  };

  testFileTokenStrictZoneConfig = {
    expr =
      (utils.cloudflare.makeConfigAttrs {
        dnsConfig = richDnsConfig;
        token = {
          type = "file";
          path = "/run/agenix/cloudflare-token";
        };
        zones."example.net" = {
          mode = "strict";
        };
      }).configAttrs;
    expected = {
      manager.include_meta = false;
      processors.ignore-root-ns.class = "octodns.processor.filter.IgnoreRootNsFilter";
      providers = {
        config = {
          class = "octodns.provider.yaml.YamlProvider";
          directory = null;
          default_ttl = 3600;
          enforce_order = true;
          escaped_semicolons = false;
          supports_root_ns = false;
        };
        cloudflare = {
          class = "octodns_cloudflare.CloudflareProvider";
          token = "env/CLOUDFLARE_API_TOKEN";
          min_ttl = 1;
        };
      };
      zones."example.net." = {
        lenient = false;
        sources = [ "config" ];
        processors = [ "ignore-root-ns" ];
        targets = [ "cloudflare" ];
      };
    };
  };

  testRichZoneRecords = {
    expr = utils.cloudflare.mkZoneRecords "example.net" richDnsConfig."example.net";
    expected = {
      "" = [
        {
          type = "MX";
          ttl = 3600;
          values = [
            {
              exchange = "mail.example.net.";
              preference = 10;
            }
          ];
        }
      ];
      "mail._domainkey" = [
        {
          type = "TXT";
          ttl = 3600;
          value = "v=DKIM1; p=abc123";
        }
      ];
      "_443._tcp" = [
        {
          type = "TLSA";
          ttl = 3600;
          values = [
            {
              usage = 3;
              selector = 1;
              matchingType = 1;
              certificateAssociationData = "9c4b5e3816504bdf4cbcfcc5c1b41ac18f2def723ec0d8299543e6d06471e610";
            }
          ];
        }
      ];
    };
  };

  testAliasZoneRecordsEnsureTrailingDot = {
    expr = utils.cloudflare.mkZoneRecords "example.com" aliasDnsConfig."example.com";
    expected = {
      "" = [
        {
          ttl = 3600;
          type = "ALIAS";
          value = "target.example.com.";
        }
      ];
      multi = [
        {
          ttl = 3600;
          type = "ALIAS";
          values = [
            "a.example.com."
            "b.example.com."
          ];
        }
      ];
    };
  };

  testDnameZoneRecordsEnsureTrailingDot = {
    expr = utils.cloudflare.mkZoneRecords "example.com" dnameDnsConfig."example.com";
    expected = {
      branch = [
        {
          ttl = 3600;
          type = "DNAME";
          value = "target.example.net.";
        }
      ];
    };
  };

  testExcludeRecordProcessor = {
    expr =
      (utils.cloudflare.makeConfigAttrs {
        dnsConfig = excludeDnsConfig;
        token = {
          type = "env";
          name = "CF_DNS_EDIT_TOKEN";
        };
        zones."example.org".excludeRecords = [
          {
            name = "dyn";
            type = "A";
          }
        ];
      }).configAttrs;
    expected = {
      manager.include_meta = false;
      processors = {
        ignore-root-ns.class = "octodns.processor.filter.IgnoreRootNsFilter";
        exclude-example-org-a-dyn-6ad2dcaf = {
          class = "octodns.processor.filter.NameRejectlistFilter";
          rejectlist = [ "dyn" ];
          include_target = true;
        };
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
        cloudflare = {
          class = "octodns_cloudflare.CloudflareProvider";
          token = "env/CF_DNS_EDIT_TOKEN";
          min_ttl = 1;
        };
      };
      zones."example.org." = {
        lenient = true;
        sources = [ "config" ];
        processors = [
          "ignore-root-ns"
          "exclude-example-org-a-dyn-6ad2dcaf"
        ];
        targets = [ "cloudflare" ];
      };
    };
  };

  testExcludeRecordProcessorNameCollisionKeepsBothRejectlists = {
    expr =
      let
        config =
          (utils.cloudflare.makeConfigAttrs {
            dnsConfig = excludeDnsConfig;
            token = {
              type = "env";
              name = "CF_DNS_EDIT_TOKEN";
            };
            zones."example.org".excludeRecords = [
              {
                name = "a.b";
                type = "A";
              }
              {
                name = "a-b";
                type = "A";
              }
            ];
          }).configAttrs;
      in
      {
        processorsForZone = config.zones."example.org.".processors;
        first = config.processors."exclude-example-org-a-a-b-6ca2927e";
        second = config.processors."exclude-example-org-a-a-b-65c4b618";
      };
    expected = {
      processorsForZone = [
        "ignore-root-ns"
        "exclude-example-org-a-a-b-6ca2927e"
        "exclude-example-org-a-a-b-65c4b618"
      ];
      first = {
        class = "octodns.processor.filter.NameRejectlistFilter";
        rejectlist = [ "a.b" ];
        include_target = true;
      };
      second = {
        class = "octodns.processor.filter.NameRejectlistFilter";
        rejectlist = [ "a-b" ];
        include_target = true;
      };
    };
  };

  testManageRecordTypesProcessor = {
    expr =
      let
        config =
          (utils.cloudflare.makeConfigAttrs {
            dnsConfig = excludeDnsConfig;
            token = {
              type = "env";
              name = "CF_DNS_EDIT_TOKEN";
            };
            zones."example.org".manageRecordTypes = [
              "A"
              "AAAA"
            ];
          }).configAttrs;
      in
      {
        processor = config.processors."manage-types-example.org";
        processorsForZone = config.zones."example.org.".processors;
      };
    expected = {
      processor = {
        class = "octodns.processor.filter.TypeAllowlistFilter";
        allowlist = [
          "A"
          "AAAA"
        ];
        include_target = true;
      };
      processorsForZone = [
        "ignore-root-ns"
        "manage-types-example.org"
      ];
    };
  };

  testManageRecordTypesAndExcludeProcessors = {
    expr =
      let
        config =
          (utils.cloudflare.makeConfigAttrs {
            dnsConfig = excludeDnsConfig;
            token = {
              type = "env";
              name = "CF_DNS_EDIT_TOKEN";
            };
            zones."example.org" = {
              manageRecordTypes = [
                "A"
                "AAAA"
              ];
              excludeRecords = [
                {
                  name = "dyn";
                  type = "A";
                }
              ];
            };
          }).configAttrs;
      in
      {
        manage = config.processors."manage-types-example.org";
        exclude = config.processors."exclude-example-org-a-dyn-6ad2dcaf";
        processorsForZone = config.zones."example.org.".processors;
      };
    expected = {
      manage = {
        class = "octodns.processor.filter.TypeAllowlistFilter";
        allowlist = [
          "A"
          "AAAA"
        ];
        include_target = true;
      };
      exclude = {
        class = "octodns.processor.filter.NameRejectlistFilter";
        rejectlist = [ "dyn" ];
        include_target = true;
      };
      processorsForZone = [
        "ignore-root-ns"
        "manage-types-example.org"
        "exclude-example-org-a-dyn-6ad2dcaf"
      ];
    };
  };
}
