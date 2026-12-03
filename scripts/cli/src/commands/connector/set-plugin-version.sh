connector="${args[--connector]}"
version="${args[--version]}"
no_install="${args[--no-install]}"
verbose="${args[--verbose]}"

connector_type=$(playground state get run.connector_type)
if [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ]
then
    logerror "❌ set-plugin-version is for self-managed connectors: Confluent Cloud picks the version of $connector_type connectors"
    exit 1
fi

if [[ ! -n "$connector" ]]
then
    connector=$(playground get-connector-list)
    if [ "$connector" == "" ]
    then
        log "💤 No $connector_type connector is running !"
        exit 1
    fi
fi

# one connector, run in a subshell by the loop below (exit ends this connector only)
function set_plugin_version_of_connector () {
    connector="$1"
    if ! get_connector_config_json "$connector"
    then
        logerror "❌ could not get the config of connector $connector"
        exit 1
    fi
    config="$curl_output"
    connector_class=$(echo "$config" | jq -r '."connector.class" // empty')
    current_setting=$(echo "$config" | jq -r '."connector.plugin.version" // empty')
    running_version=$(playground connector status --connector "$connector" --json 2>/dev/null | jq -r '.[0].version // empty' 2>/dev/null)
    if [ -z "$running_version" ]
    then
        logerror "❌ the status of $connector has no plugin version: several versions of a plugin on one worker (KIP-891) need CP 8.1 or later"
        exit 1
    fi

    # the versions of the class installed on the worker, from playground connector plugins (class, version, type)
    installed_versions=$(playground connector plugins 2>/dev/null | awk -v c="$connector_class" '$1 == c {print $2}' | sort -V | tr '\n' ' ' | sed 's/ $//')
    log "🔢 $connector ($connector_class) runs $running_version (connector.plugin.version: ${current_setting:-not set}), installed on the worker: ${installed_versions:-?}"

    if [ "$version" == "latest" ]
    then
        if [ -z "$current_setting" ]
        then
            log "👻 connector.plugin.version is not set: $connector already runs the latest version installed"
            exit 0
        fi
        log "🔢 removing connector.plugin.version: $connector runs the latest version installed"
        new_config=$(echo "$config" | jq 'del(."connector.plugin.version")')
    else
        # a single version must be installed; a range ([1.7.0,1.7.13), (,1.7.14]…) is checked by the worker
        if [[ "$version" != \[* ]] && [[ "$version" != \(* ]] && [ -n "$installed_versions" ] && [[ " $installed_versions " != *" $version "* ]]
        then
            environment=$(playground state get run.environment)
            if [[ -n "$no_install" ]] || [[ "$environment" == cfk* ]] || [[ "$environment" == ansible* ]]
            then
                logerror "❌ $connector_class $version is not installed on the worker (installed: $installed_versions)"
                log "🎓 install it next to the version of the example: playground run -f <example> --connector-extra-version $version"
                exit 1
            fi

            # the Confluent Hub plugin of the example (confluent-hub/<owner>-<name>, mounted in the worker) with the class
            class_path="${connector_class//.//}.class"
            plugin=""
            for plugin_folder in "$root_folder"/confluent-hub/*/
            do
                for jar in "$plugin_folder"lib/*.jar
                do
                    if [ -f "$jar" ] && unzip -l "$jar" 2>/dev/null | grep -q " $class_path$"
                    then
                        full_connector_name=$(basename "$plugin_folder")
                        plugin="$(echo "$full_connector_name" | cut -d'-' -f1)/$(echo "$full_connector_name" | cut -d'-' -f2-)"
                        break 2
                    fi
                done
            done
            if [ -z "$plugin" ]
            then
                logerror "❌ $connector_class $version is not installed on the worker (installed: $installed_versions), and the Confluent Hub plugin of the example with this class was not found in confluent-hub/"
                exit 1
            fi

            log "📥 $connector_class $version is not installed on the worker (installed: $installed_versions): installing $plugin:$version"
            connect_image=$(docker inspect -f '{{.Config.Image}}' connect 2>/dev/null)
            export CP_CONNECT_IMAGE="${connect_image%:*}"
            export CP_CONNECT_TAG="${connect_image##*:}"
            if ! install_additional_connector_version "$version" "$plugin"
            then
                exit 1
            fi
            # update-version installs the connector again: with this version too
            extra_versions=$(playground state get run.connector_extra_version 2>/dev/null)
            if [[ ",$extra_versions," != *",$plugin:$version,"* ]]
            then
                playground state set run.connector_extra_version "${extra_versions:+$extra_versions,}$plugin:$version"
            fi

            log "🔄 restarting the connect worker(s): a worker scans its plugin path only at startup (every connector restarts)"
            for connect_container in connect connect2 connect3
            do
                if [ "$(docker inspect -f '{{.State.Running}}' "$connect_container" 2>/dev/null)" == "true" ]
                then
                    playground container restart --container "$connect_container"
                fi
            done
            wait_container_ready
            installed_versions=$(playground connector plugins 2>/dev/null | awk -v c="$connector_class" '$1 == c {print $2}' | sort -V | tr '\n' ' ' | sed 's/ $//')
            if [[ " $installed_versions " != *" $version "* ]]
            then
                logerror "❌ $connector_class $version is still not listed by the worker after the restart (installed: $installed_versions)"
                exit 1
            fi
            log "✅ installed on the worker: $installed_versions"
        fi
        if [ "$current_setting" == "$version" ]
        then
            log "👻 connector.plugin.version is already $version"
            exit 0
        fi
        log "🔢 setting connector.plugin.version=$version"
        new_config=$(echo "$config" | jq --arg v "$version" '. + {"connector.plugin.version": $v}')
    fi

    # create-or-update validates, updates and waits for the connector and its tasks to be RUNNING
    echo "$new_config" | jq 'del(.name)' | playground connector create-or-update --connector "$connector" --no-clipboard
    playground connector status --connector "$connector"
}

items=($connector)
if [ ${#items[@]} -gt 1 ]
then
    log "✨ --connector flag was not provided, applying command to all connectors"
fi
failed=0
for connector in "${items[@]}"
do
    if ! ( set_plugin_version_of_connector "$connector" )
    then
        failed=1
    fi
done
exit $failed
