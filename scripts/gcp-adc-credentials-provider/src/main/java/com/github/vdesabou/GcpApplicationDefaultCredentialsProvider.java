package com.github.vdesabou;

import com.google.api.gax.core.CredentialsProvider;
import com.google.auth.Credentials;
import com.google.auth.oauth2.GoogleCredentials;

import java.io.IOException;
import java.util.Collections;

/**
 * Credentials provider for the *.credentials.provider.class hook of the self-managed GCS sink, GCS source and
 * Confluent's Pub/Sub source connectors: Application Default Credentials resolved from the worker environment
 * (GOOGLE_APPLICATION_CREDENTIALS, gcloud login, GKE Workload Identity, metadata server), no credentials JSON in the
 * connector config.
 *
 * Custom code for kafka-docker-playground examples, not supported by Confluent.
 */
public class GcpApplicationDefaultCredentialsProvider implements CredentialsProvider {

    private static final String CLOUD_PLATFORM_SCOPE = "https://www.googleapis.com/auth/cloud-platform";

    public GcpApplicationDefaultCredentialsProvider() {
    }

    @Override
    public Credentials getCredentials() throws IOException {
        GoogleCredentials adc = GoogleCredentials.getApplicationDefault();
        if (adc.createScopedRequired()) {
            adc = adc.createScoped(Collections.singletonList(CLOUD_PLATFORM_SCOPE));
        }
        return adc;
    }
}
