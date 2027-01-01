defmodule Ex.MCP.Tools do
  @moduledoc """
  Tool definitions and JSON Schemas exposed by the Hex MCP server.
  """

  @schema_draft "https://json-schema.org/draft/2020-12/schema"

  @package_name_prop %{
    "type" => "string",
    "description" => "Name of the package on hex.pm."
  }

  @version_prop %{
    "type" => "string",
    "description" => "Specific package version. Defaults to the latest stable version."
  }

  @limit_prop %{
    "type" => "integer",
    "minimum" => 1,
    "maximum" => 100,
    "description" => "Maximum number of results to return, between 1 and 100."
  }

  @max_chars_prop %{
    "type" => "integer",
    "minimum" => 1,
    "maximum" => 200_000,
    "description" => "Maximum number of text characters to return, between 1 and 200000."
  }

  @doc """
  Returns all tool definitions in the shape expected by `tools/list`.
  """
  @spec all() :: [map()]
  def all do
    [
      %{
        "name" => "search_packages",
        "description" =>
          "Search packages on hex.pm by name or keyword, returning matching packages with descriptions and download counts.",
        "inputSchema" =>
          schema("SearchPackagesParams", %{"query" => query_prop(), "limit" => @limit_prop}, [
            "query"
          ]),
        "outputSchema" => search_packages_output_schema()
      },
      %{
        "name" => "get_package_info",
        "description" =>
          "Get detailed hex.pm information for a package: description, latest version, hexdocs link, source links, licenses, and downloads.",
        "inputSchema" =>
          schema("PackageNameParams", %{"name" => @package_name_prop}, ["name"]),
        "outputSchema" => package_info_output_schema()
      },
      %{
        "name" => "get_package_versions",
        "description" =>
          "List published versions of a package from hex.pm, including publication dates, download counts, documentation availability, and retirement status.",
        "inputSchema" =>
          schema(
            "PackageVersionsParams",
            %{
              "name" => @package_name_prop,
              "limit" =>
                Map.put(
                  @limit_prop,
                  "description",
                  "Maximum number of versions to return, between 1 and 100. Defaults to 20."
                )
            },
            ["name"]
          ),
        "outputSchema" => package_versions_output_schema()
      },
      %{
        "name" => "get_package_dependencies",
        "description" =>
          "Get the dependencies of a package version from hex.pm. If no version is specified, the latest stable version is used.",
        "inputSchema" =>
          schema(
            "PackageVersionParams",
            %{"name" => @package_name_prop, "version" => @version_prop},
            ["name"]
          ),
        "outputSchema" => package_dependencies_output_schema()
      },
      %{
        "name" => "get_package_documentation",
        "description" =>
          "Get hexdocs.pm documentation links and availability for a package version, together with custom documentation, homepage, repository, readme, and hex.pm links. If no version is specified, the latest stable version is used.",
        "inputSchema" =>
          schema(
            "PackageVersionParams",
            %{"name" => @package_name_prop, "version" => @version_prop},
            ["name"]
          ),
        "outputSchema" => package_documentation_output_schema()
      },
      %{
        "name" => "get_package_readme",
        "description" =>
          "Get the readme for a package version as plain text from hexdocs.pm. If no version is specified, the latest stable version is used. The result is truncated to max_chars.",
        "inputSchema" =>
          schema(
            "PackageReadmeParams",
            %{
              "name" => @package_name_prop,
              "version" => @version_prop,
              "max_chars" =>
                Map.put(
                  @max_chars_prop,
                  "description",
                  "Maximum number of text characters to return, between 1 and 200000. Defaults to 20000."
                )
            },
            ["name"]
          ),
        "outputSchema" => package_readme_output_schema()
      },
      %{
        "name" => "get_package_docs",
        "description" =>
          "Fetch a documentation page for a package version live from hexdocs.pm as plain text. If no version is specified, the latest stable version is used. The page path defaults to readme.html. The result is truncated to max_chars.",
        "inputSchema" =>
          schema(
            "PackageDocsParams",
            %{
              "name" => @package_name_prop,
              "version" => @version_prop,
              "page" => %{
                "type" => "string",
                "description" =>
                  "Documentation page path relative to the package's hexdocs root, for example `readme.html` or `Jason.html`. Defaults to `readme.html`."
              },
              "max_chars" =>
                Map.put(
                  @max_chars_prop,
                  "description",
                  "Maximum number of text characters to return, between 1 and 200000. Defaults to 20000."
                )
            },
            ["name"]
          ),
        "outputSchema" => package_docs_output_schema()
      }
    ]
  end

  @doc """
  Returns the tool names in registration order.
  """
  @spec names() :: [String.t()]
  def names, do: Enum.map(all(), & &1["name"])

  defp query_prop do
    %{
      "type" => "string",
      "description" => "Search query string, for example a package name or keyword."
    }
  end

  defp schema(title, properties, required) do
    %{
      "$schema" => @schema_draft,
      "title" => title,
      "type" => "object",
      "properties" => properties,
      "required" => required
    }
  end

  defp output_schema(title, properties, required), do: schema(title, properties, required)

  defp nullable_string(description) do
    %{"type" => ["string", "null"], "description" => description}
  end

  defp nullable_integer(description) do
    %{"type" => ["integer", "null"], "description" => description}
  end

  defp string_array(description) do
    %{"type" => "array", "items" => %{"type" => "string"}, "description" => description}
  end

  defp package_summary_schema do
    %{
      "type" => "object",
      "properties" => %{
        "name" => %{"type" => "string", "description" => "Package name."},
        "latest_version" =>
          nullable_string("Latest version published on hex.pm, including pre-releases."),
        "latest_stable_version" =>
          nullable_string("Latest stable version reported by hex.pm, if any."),
        "description" =>
          nullable_string("Package description, if provided by the author."),
        "downloads" => %{"type" => "integer", "description" => "Total number of downloads."}
      },
      "required" => [
        "name",
        "latest_version",
        "latest_stable_version",
        "description",
        "downloads"
      ]
    }
  end

  defp package_version_schema do
    %{
      "type" => "object",
      "properties" => %{
        "version" => %{"type" => "string", "description" => "Version number."},
        "inserted_at" => nullable_string("Publication timestamp in RFC 3339 format."),
        "downloads" => nullable_integer("Total downloads for this version."),
        "has_docs" => %{
          "type" => "boolean",
          "description" => "Whether hexdocs documentation is published for this version."
        },
        "retired" => %{
          "type" => "boolean",
          "description" => "Whether this version has been retired."
        }
      },
      "required" => ["version", "inserted_at", "downloads", "has_docs", "retired"]
    }
  end

  defp package_dependency_schema do
    %{
      "type" => "object",
      "properties" => %{
        "name" => %{"type" => "string", "description" => "Dependency package name."},
        "requirement" =>
          nullable_string("Version requirement string, if provided by the release."),
        "optional" => %{"type" => "boolean", "description" => "Whether the dependency is optional."},
        "app" => nullable_string("OTP application name of the dependency, if provided.")
      },
      "required" => ["name", "requirement", "optional", "app"]
    }
  end

  defp search_packages_output_schema do
    output_schema(
      "SearchPackagesOutput",
      %{
        "query" => %{"type" => "string", "description" => "Query that was executed."},
        "limit" => %{"type" => "integer", "description" => "Maximum number of results requested."},
        "returned" => %{"type" => "integer", "description" => "Number of packages returned."},
        "packages" => %{
          "type" => "array",
          "description" => "Matching packages.",
          "items" => package_summary_schema()
        }
      },
      ["query", "limit", "returned", "packages"]
    )
  end

  defp package_info_output_schema do
    output_schema(
      "PackageInfo",
      %{
        "name" => %{"type" => "string", "description" => "Package name."},
        "version" => %{
          "type" => "string",
          "description" =>
            "Latest stable version, or the newest version if no stable release exists."
        },
        "latest_version" => %{
          "type" => "string",
          "description" => "Newest version, including pre-releases."
        },
        "latest_stable_version" =>
          nullable_string("Latest stable version reported by hex.pm, if any."),
        "description" => nullable_string("Package description, if provided by the author."),
        "licenses" => string_array("License identifiers declared by the package."),
        "links" => %{
          "type" => "object",
          "description" => "Project links declared by the package.",
          "additionalProperties" => %{"type" => "string"}
        },
        "documentation" =>
          nullable_string("Custom documentation URL configured by the author, if any."),
        "docs_url" => %{
          "type" => "string",
          "description" => "Canonical hexdocs URL for the resolved version."
        },
        "docs_html_url" =>
          nullable_string("Documentation URL reported by hex.pm, if available."),
        "hex_url" => %{"type" => "string", "description" => "Canonical hex.pm package URL."},
        "homepage" => nullable_string("Homepage URL, if any."),
        "repository" => nullable_string("Source repository URL, if any."),
        "downloads" => %{"type" => "integer", "description" => "Total number of downloads."},
        "recent_downloads" =>
          nullable_integer("Downloads in the recent period reported by hex.pm."),
        "releases_count" => %{
          "type" => "integer",
          "description" => "Number of published releases."
        },
        "inserted_at" => nullable_string("Creation timestamp in RFC 3339 format."),
        "updated_at" => nullable_string("Last update timestamp in RFC 3339 format.")
      },
      [
        "name",
        "version",
        "latest_version",
        "latest_stable_version",
        "description",
        "licenses",
        "links",
        "documentation",
        "docs_url",
        "docs_html_url",
        "hex_url",
        "homepage",
        "repository",
        "downloads",
        "recent_downloads",
        "releases_count",
        "inserted_at",
        "updated_at"
      ]
    )
  end

  defp package_versions_output_schema do
    output_schema(
      "PackageVersionsOutput",
      %{
        "name" => %{"type" => "string", "description" => "Package name."},
        "total_versions" => %{
          "type" => "integer",
          "description" => "Total number of published versions."
        },
        "returned" => %{
          "type" => "integer",
          "description" => "Number of versions included in this response."
        },
        "versions" => %{
          "type" => "array",
          "description" => "Published versions as reported by hex.pm.",
          "items" => package_version_schema()
        }
      },
      ["name", "total_versions", "returned", "versions"]
    )
  end

  defp package_dependencies_output_schema do
    output_schema(
      "PackageDependenciesOutput",
      %{
        "name" => %{"type" => "string", "description" => "Package name."},
        "version" => %{
          "type" => "string",
          "description" => "Package version whose dependencies were resolved."
        },
        "total_dependencies" => %{
          "type" => "integer",
          "description" => "Number of dependencies returned."
        },
        "dependencies" => %{
          "type" => "array",
          "description" => "Dependencies of the package version.",
          "items" => package_dependency_schema()
        }
      },
      ["name", "version", "total_dependencies", "dependencies"]
    )
  end

  defp package_documentation_output_schema do
    output_schema(
      "PackageDocumentation",
      %{
        "name" => %{"type" => "string", "description" => "Package name."},
        "version" => %{"type" => "string", "description" => "Resolved package version."},
        "docs_available" => %{
          "type" => "boolean",
          "description" => "Whether hexdocs documentation is available for this version."
        },
        "docs_url" => %{
          "type" => "string",
          "description" => "Link to the documentation on hexdocs.pm for this version."
        },
        "docs_latest_url" => %{
          "type" => "string",
          "description" => "Link to the latest hexdocs documentation."
        },
        "readme_url" => %{
          "type" => "string",
          "description" => "Link to the readme on hexdocs.pm for this version."
        },
        "hex_url" => %{
          "type" => "string",
          "description" => "Link to the package release on hex.pm."
        },
        "hex_latest_url" => %{
          "type" => "string",
          "description" => "Link to the latest package page on hex.pm."
        },
        "docs_html_url" => nullable_string("Documentation URL reported by hex.pm, if available."),
        "custom_documentation" =>
          nullable_string("Custom documentation URL configured by the author, if any."),
        "homepage" => nullable_string("Homepage URL, if any."),
        "repository" => nullable_string("Repository URL, if any."),
        "links" => %{
          "type" => "object",
          "description" => "Project links declared by the package.",
          "additionalProperties" => %{"type" => "string"}
        }
      },
      [
        "name",
        "version",
        "docs_available",
        "docs_url",
        "docs_latest_url",
        "readme_url",
        "hex_url",
        "hex_latest_url",
        "docs_html_url",
        "custom_documentation",
        "homepage",
        "repository",
        "links"
      ]
    )
  end

  defp package_readme_output_schema do
    output_schema(
      "PackageReadme",
      %{
        "name" => %{"type" => "string", "description" => "Package name."},
        "version" => %{"type" => "string", "description" => "Resolved package version."},
        "content" => %{
          "type" => "string",
          "description" => "Plain-text readme content, converted from hexdocs.pm HTML."
        },
        "truncated" => %{
          "type" => "boolean",
          "description" => "Whether the content was truncated to the requested maximum length."
        }
      },
      ["name", "version", "content", "truncated"]
    )
  end

  defp package_docs_output_schema do
    output_schema(
      "PackageDocs",
      %{
        "name" => %{"type" => "string", "description" => "Package name."},
        "version" => %{"type" => "string", "description" => "Resolved package version."},
        "page" => %{
          "type" => "string",
          "description" => "Documentation page path that was fetched."
        },
        "url" => %{
          "type" => "string",
          "description" => "URL that was fetched from hexdocs.pm."
        },
        "content" => %{
          "type" => "string",
          "description" => "Plain-text documentation content, converted from hexdocs.pm HTML."
        },
        "truncated" => %{
          "type" => "boolean",
          "description" => "Whether the content was truncated to the requested maximum length."
        }
      },
      ["name", "version", "page", "url", "content", "truncated"]
    )
  end
end
