defmodule Rs.MCP.Tools do
  @moduledoc """
  Tool definitions and JSON Schemas exposed by the MCP server.
  """

  @schema_draft "https://json-schema.org/draft/2020-12/schema"

  @crate_name_prop %{
    "type" => "string",
    "description" => "Name of the crate on crates.io."
  }

  @version_prop %{
    "type" => "string",
    "description" => "Specific crate version. Defaults to the latest stable version."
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
        "name" => "search_crates",
        "description" =>
          "Search crates on crates.io by name or keyword, returning matching crates with descriptions and download counts.",
        "inputSchema" =>
          schema("SearchCratesParams", %{"query" => query_prop(), "limit" => @limit_prop}, [
            "query"
          ]),
        "outputSchema" => search_crates_output_schema()
      },
      %{
        "name" => "get_crate_info",
        "description" =>
          "Get detailed crates.io information for a crate: description, latest version, docs.rs link, homepage, repository, license, keywords, categories, and downloads.",
        "inputSchema" =>
          schema("CrateNameParams", %{"name" => @crate_name_prop}, ["name"]),
        "outputSchema" => crate_info_output_schema()
      },
      %{
        "name" => "get_crate_versions",
        "description" =>
          "List published versions of a crate from crates.io, including publication dates, download counts, yank status, licenses, and feature flags.",
        "inputSchema" =>
          schema(
            "CrateVersionsParams",
            %{
              "name" => @crate_name_prop,
              "limit" => Map.put(@limit_prop, "description", "Maximum number of versions to return, between 1 and 100. Defaults to 20.")
            },
            ["name"]
          ),
        "outputSchema" => crate_versions_output_schema()
      },
      %{
        "name" => "get_crate_dependencies",
        "description" =>
          "Get the dependencies of a crate version from crates.io. If no version is specified, the latest stable version is used.",
        "inputSchema" =>
          schema(
            "CrateVersionParams",
            %{"name" => @crate_name_prop, "version" => @version_prop},
            ["name"]
          ),
        "outputSchema" => crate_dependencies_output_schema()
      },
      %{
        "name" => "get_crate_documentation",
        "description" =>
          "Get docs.rs documentation links and availability for a crate version, together with custom documentation, homepage, repository, and readme links from crates.io. If no version is specified, the latest stable version is used.",
        "inputSchema" =>
          schema(
            "CrateVersionParams",
            %{"name" => @crate_name_prop, "version" => @version_prop},
            ["name"]
          ),
        "outputSchema" => crate_documentation_output_schema()
      },
      %{
        "name" => "get_crate_readme",
        "description" =>
          "Get the readme for a crate version as plain text. If no version is specified, the latest stable version is used. The result is truncated to max_chars.",
        "inputSchema" =>
          schema(
            "CrateReadmeParams",
            %{
              "name" => @crate_name_prop,
              "version" => @version_prop,
              "max_chars" =>
                Map.put(@max_chars_prop, "description", "Maximum number of text characters to return, between 1 and 200000. Defaults to 20000.")
            },
            ["name"]
          ),
        "outputSchema" => crate_readme_output_schema()
      },
      %{
        "name" => "get_crate_docs",
        "description" =>
          "Fetch a documentation page for a crate version live from docs.rs as plain text. If no version is specified, the latest stable version is used. The page path defaults to index.html. The result is truncated to max_chars.",
        "inputSchema" =>
          schema(
            "CrateDocsParams",
            %{
              "name" => @crate_name_prop,
              "version" => @version_prop,
              "page" => %{
                "type" => "string",
                "description" =>
                  "Documentation page path relative to the crate's docs.rs root, for example `index.html` or `de/trait.Deserialize.html`. Defaults to `index.html`."
              },
              "max_chars" =>
                Map.put(@max_chars_prop, "description", "Maximum number of text characters to return, between 1 and 200000. Defaults to 20000.")
            },
            ["name"]
          ),
        "outputSchema" => crate_docs_output_schema()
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
      "description" => "Search query string, for example a crate name or keyword."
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

  defp output_schema(title, properties, required) do
    schema(title, properties, required)
  end

  defp nullable_string(description) do
    %{"type" => ["string", "null"], "description" => description}
  end

  defp nullable_integer(description) do
    %{"type" => ["integer", "null"], "description" => description}
  end

  defp string_array(description) do
    %{"type" => "array", "items" => %{"type" => "string"}, "description" => description}
  end

  defp crate_summary_schema do
    %{
      "type" => "object",
      "properties" => %{
        "name" => %{"type" => "string", "description" => "Crate name."},
        "max_version" => %{
          "type" => "string",
          "description" => "Latest version published on crates.io."
        },
        "description" => nullable_string("Crate description, if provided by the author."),
        "downloads" => %{"type" => "integer", "description" => "Total number of downloads."}
      },
      "required" => ["name", "max_version", "description", "downloads"]
    }
  end

  defp crate_version_schema do
    %{
      "type" => "object",
      "properties" => %{
        "num" => %{"type" => "string", "description" => "Version number."},
        "created_at" => %{
          "type" => "string",
          "description" => "Publication timestamp in RFC 3339 format."
        },
        "downloads" => %{"type" => "integer", "description" => "Total downloads for this version."},
        "yanked" => %{"type" => "boolean", "description" => "Whether this version has been yanked."},
        "license" => nullable_string("License expression for this version, if available."),
        "features" => %{
          "type" => "object",
          "description" => "Feature flags defined by this version.",
          "additionalProperties" => %{"type" => "array", "items" => %{"type" => "string"}}
        }
      },
      "required" => ["num", "created_at", "downloads", "yanked", "license", "features"]
    }
  end

  defp crate_dependency_schema do
    %{
      "type" => "object",
      "properties" => %{
        "name" => %{"type" => "string", "description" => "Dependency crate name."},
        "req" => %{"type" => "string", "description" => "Semver requirement string."},
        "kind" => %{
          "type" => "string",
          "description" => "Dependency kind: `normal`, `dev`, or `build`."
        },
        "optional" => %{"type" => "boolean", "description" => "Whether the dependency is optional."},
        "default_features" => %{
          "type" => "boolean",
          "description" => "Whether default features are enabled."
        },
        "features" => string_array("Features requested from the dependency."),
        "target" => nullable_string("Target platform condition, if any.")
      },
      "required" => [
        "name",
        "req",
        "kind",
        "optional",
        "default_features",
        "features",
        "target"
      ]
    }
  end

  defp search_crates_output_schema do
    output_schema(
      "SearchCratesOutput",
      %{
        "query" => %{"type" => "string", "description" => "Query that was executed."},
        "limit" => %{"type" => "integer", "description" => "Maximum number of results requested."},
        "returned" => %{"type" => "integer", "description" => "Number of crates returned."},
        "crates" => %{
          "type" => "array",
          "description" => "Matching crates.",
          "items" => crate_summary_schema()
        }
      },
      ["query", "limit", "returned", "crates"]
    )
  end

  defp crate_info_output_schema do
    output_schema(
      "CrateInfo",
      %{
        "name" => %{"type" => "string", "description" => "Crate name."},
        "version" => %{
          "type" => "string",
          "description" => "Latest stable version, or the newest version if no stable release exists."
        },
        "max_version" => %{
          "type" => "string",
          "description" => "Newest version, including pre-releases."
        },
        "max_stable_version" =>
          nullable_string("Latest stable version reported by crates.io, if any."),
        "description" => nullable_string("Crate description, if provided by the author."),
        "documentation" =>
          nullable_string("Documentation URL configured by the author, if any."),
        "docs_rs_url" => %{
          "type" => "string",
          "description" => "Canonical docs.rs URL for the latest version."
        },
        "homepage" => nullable_string("Homepage URL, if any."),
        "repository" => nullable_string("Source repository URL, if any."),
        "license" => nullable_string("License expression for the latest version, if available."),
        "keywords" => string_array("Keywords associated with the crate."),
        "categories" => string_array("Category slugs associated with the crate."),
        "downloads" => %{"type" => "integer", "description" => "Total number of downloads."},
        "recent_downloads" =>
          nullable_integer("Downloads in the recent period reported by crates.io."),
        "created_at" => %{
          "type" => "string",
          "description" => "Creation timestamp in RFC 3339 format."
        },
        "updated_at" => %{
          "type" => "string",
          "description" => "Last update timestamp in RFC 3339 format."
        }
      },
      [
        "name",
        "version",
        "max_version",
        "max_stable_version",
        "description",
        "documentation",
        "docs_rs_url",
        "homepage",
        "repository",
        "license",
        "keywords",
        "categories",
        "downloads",
        "recent_downloads",
        "created_at",
        "updated_at"
      ]
    )
  end

  defp crate_versions_output_schema do
    output_schema(
      "CrateVersionsOutput",
      %{
        "name" => %{"type" => "string", "description" => "Crate name."},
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
          "description" => "Published versions, newest first as reported by crates.io.",
          "items" => crate_version_schema()
        }
      },
      ["name", "total_versions", "returned", "versions"]
    )
  end

  defp crate_dependencies_output_schema do
    output_schema(
      "CrateDependenciesOutput",
      %{
        "name" => %{"type" => "string", "description" => "Crate name."},
        "version" => %{
          "type" => "string",
          "description" => "Crate version whose dependencies were resolved."
        },
        "total_dependencies" => %{
          "type" => "integer",
          "description" => "Number of dependencies returned."
        },
        "dependencies" => %{
          "type" => "array",
          "description" => "Dependencies of the crate version.",
          "items" => crate_dependency_schema()
        }
      },
      ["name", "version", "total_dependencies", "dependencies"]
    )
  end

  defp crate_documentation_output_schema do
    output_schema(
      "CrateDocumentation",
      %{
        "name" => %{"type" => "string", "description" => "Crate name."},
        "version" => %{"type" => "string", "description" => "Resolved crate version."},
        "docs_rs_available" => %{
          "type" => "boolean",
          "description" => "Whether the docs.rs crate page is available for this version."
        },
        "docs_rs_url" => %{
          "type" => "string",
          "description" => "Link to the documentation on docs.rs for this version."
        },
        "docs_rs_crate_page_url" => %{
          "type" => "string",
          "description" => "Link to the docs.rs crate page for this version."
        },
        "docs_rs_latest_url" => %{
          "type" => "string",
          "description" => "Link to the latest docs.rs documentation."
        },
        "readme_url" => %{
          "type" => "string",
          "description" => "Link to the readme on crates.io for this version."
        },
        "custom_documentation" =>
          nullable_string("Custom documentation URL configured by the author, if any."),
        "homepage" => nullable_string("Homepage URL, if any."),
        "repository" => nullable_string("Repository URL, if any.")
      },
      [
        "name",
        "version",
        "docs_rs_available",
        "docs_rs_url",
        "docs_rs_crate_page_url",
        "docs_rs_latest_url",
        "readme_url",
        "custom_documentation",
        "homepage",
        "repository"
      ]
    )
  end

  defp crate_readme_output_schema do
    output_schema(
      "CrateReadme",
      %{
        "name" => %{"type" => "string", "description" => "Crate name."},
        "version" => %{"type" => "string", "description" => "Resolved crate version."},
        "content" => %{
          "type" => "string",
          "description" => "Plain-text readme content, converted from crates.io HTML."
        },
        "truncated" => %{
          "type" => "boolean",
          "description" => "Whether the content was truncated to the requested maximum length."
        }
      },
      ["name", "version", "content", "truncated"]
    )
  end

  defp crate_docs_output_schema do
    output_schema(
      "CrateDocs",
      %{
        "name" => %{"type" => "string", "description" => "Crate name."},
        "version" => %{"type" => "string", "description" => "Resolved crate version."},
        "page" => %{
          "type" => "string",
          "description" => "Documentation page path that was fetched."
        },
        "url" => %{
          "type" => "string",
          "description" => "URL that was fetched from docs.rs."
        },
        "content" => %{
          "type" => "string",
          "description" => "Plain-text documentation content, converted from docs.rs HTML."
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
