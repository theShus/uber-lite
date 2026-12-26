"""The trace survives a Kafka message: what the producer writes in the header, the consumer continues."""

import pytest
from opentelemetry import trace
from opentelemetry.sdk.trace import TracerProvider

from app.core import kafka
from app.core.propagation import continue_trace, current_traceparent

tracer = TracerProvider().get_tracer("test")


class FakeBroker:
    """Stands in for librdkafka's Producer: keeps the last message."""

    def __init__(self, _config):
        pass

    def poll(self, _timeout):
        pass

    def flush(self, _timeout):
        return 0

    def produce(self, topic, key, value, headers, on_delivery):
        self.message = FakeMessage(value, headers)


class FakeMessage:
    def __init__(self, value, headers):
        self._value, self._headers = value, headers

    def value(self):
        return self._value

    def headers(self):
        return self._headers


@pytest.fixture
def producer(monkeypatch):
    monkeypatch.setenv("KAFKA_BOOTSTRAP", "kafka:9092")
    monkeypatch.setattr(kafka, "Producer", FakeBroker)
    monkeypatch.setattr(kafka, "tracer", tracer)
    producer = kafka.KafkaProducer("test")
    yield producer
    producer.close()


def trace_id() -> int:
    return trace.get_current_span().get_span_context().trace_id


def test_the_consumer_continues_the_producers_trace(producer):
    with tracer.start_as_current_span("POST /rides"):
        sent = trace_id()
        producer.produce("ride.requested", "r1", {"ride_id": "r1"})
    seen = []
    worker = kafka.ConsumerWorker(
        "test", "group", "ride.requested", lambda event, _msg: seen.append((event, trace_id()))
    )
    worker._handle(producer._producer.message)
    assert seen == [({"ride_id": "r1"}, sent)]
    assert trace_id() == 0  # nothing leaks into the next message


def test_a_message_without_a_trace_is_still_handled(producer):
    producer.produce("ride.requested", "r1", {"ride_id": "r1"})
    message = producer._producer.message
    assert message.headers() is None
    seen = []
    kafka.ConsumerWorker("test", "group", "t", lambda event, _msg: seen.append(event))._handle(message)
    assert seen == [{"ride_id": "r1"}]


def test_a_handler_error_still_reaches_the_retry_loop(producer):
    def fail(_event, _msg):
        raise RuntimeError("database is down")

    producer.produce("t", "k", {})
    with pytest.raises(RuntimeError):
        kafka.ConsumerWorker("test", "group", "t", fail)._handle(producer._producer.message)


def test_continue_trace_ignores_nothing_and_garbage():
    for value in (None, "", "not-a-traceparent"):
        with continue_trace(value):
            assert current_traceparent() is None
