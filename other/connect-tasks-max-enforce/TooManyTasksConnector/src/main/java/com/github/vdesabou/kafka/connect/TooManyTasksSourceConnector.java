package com.github.vdesabou.kafka.connect;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.apache.kafka.common.config.ConfigDef;
import org.apache.kafka.connect.connector.Task;
import org.apache.kafka.connect.source.SourceConnector;

/**
 * A source connector that does not respect tasks.max: taskConfigs(maxTasks) returns maxTasks + extra.tasks task
 * configs. Since Apache Kafka 3.8 (KIP-1004), the worker refuses that unless the connector sets tasks.max.enforce=false.
 */
public class TooManyTasksSourceConnector extends SourceConnector {

    static final String TOPIC_CONFIG = "topic";
    static final String EXTRA_TASKS_CONFIG = "extra.tasks";

    static final ConfigDef CONFIG_DEF = new ConfigDef()
            .define(TOPIC_CONFIG, ConfigDef.Type.STRING, "too-many-tasks", ConfigDef.Importance.HIGH,
                    "Topic the tasks write to")
            .define(EXTRA_TASKS_CONFIG, ConfigDef.Type.INT, 2, ConfigDef.Importance.HIGH,
                    "How many task configs to return on top of tasks.max");

    private Map<String, String> props;

    @Override
    public void start(Map<String, String> props) {
        this.props = props;
    }

    @Override
    public Class<? extends Task> taskClass() {
        return TooManyTasksSourceTask.class;
    }

    @Override
    public List<Map<String, String>> taskConfigs(int maxTasks) {
        int extra = Integer.parseInt(props.getOrDefault(EXTRA_TASKS_CONFIG, "2"));
        List<Map<String, String>> configs = new ArrayList<>();
        for (int i = 0; i < maxTasks + extra; i++) {
            Map<String, String> config = new HashMap<>(props);
            config.put("task.index", String.valueOf(i));
            configs.add(config);
        }
        return configs;
    }

    @Override
    public void stop() {
    }

    @Override
    public ConfigDef config() {
        return CONFIG_DEF;
    }

    @Override
    public String version() {
        return "1.0.0";
    }
}
