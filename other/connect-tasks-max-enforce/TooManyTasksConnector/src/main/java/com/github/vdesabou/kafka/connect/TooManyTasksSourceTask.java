package com.github.vdesabou.kafka.connect;

import java.util.Collections;
import java.util.List;
import java.util.Map;

import org.apache.kafka.connect.data.Schema;
import org.apache.kafka.connect.source.SourceRecord;
import org.apache.kafka.connect.source.SourceTask;

/** Writes one record per second: "task <index>" */
public class TooManyTasksSourceTask extends SourceTask {

    private String topic;
    private String index;
    private long count;

    @Override
    public void start(Map<String, String> props) {
        topic = props.getOrDefault(TooManyTasksSourceConnector.TOPIC_CONFIG, "too-many-tasks");
        index = props.getOrDefault("task.index", "?");
        Map<String, Object> offset = context.offsetStorageReader().offset(Collections.singletonMap("task", index));
        count = offset == null ? 0 : ((Number) offset.get("count")).longValue();
    }

    @Override
    public List<SourceRecord> poll() throws InterruptedException {
        Thread.sleep(1000);
        count++;
        return Collections.singletonList(new SourceRecord(
                Collections.singletonMap("task", index), Collections.singletonMap("count", count),
                topic, null, Schema.STRING_SCHEMA, "task " + index, Schema.STRING_SCHEMA, "task " + index + " record " + count));
    }

    @Override
    public void stop() {
    }

    @Override
    public String version() {
        return "1.0.0";
    }
}
