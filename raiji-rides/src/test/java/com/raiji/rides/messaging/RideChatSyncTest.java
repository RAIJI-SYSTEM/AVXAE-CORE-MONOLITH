package com.raiji.rides.messaging;

import java.time.Clock;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Optional;
import java.util.UUID;

import com.raiji.common.enums.RideStatus;
import com.raiji.rides.domain.Ride;
import com.raiji.rides.repository.RidePassengerRepository;
import com.raiji.rides.repository.RideRepository;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.ArgumentCaptor;
import org.springframework.amqp.AmqpException;
import org.springframework.amqp.rabbit.core.RabbitTemplate;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

@ExtendWith(OutputCaptureExtension.class)
class RideChatSyncTest {

    private static final UUID RIDE_ID = UUID.randomUUID();
    private static final Instant NOW = Instant.parse("2026-12-05T12:00:00Z");

    private RideRepository rides;
    private RidePassengerRepository passengers;
    private RabbitTemplate rabbit;
    private RideChatSync sync;

    @BeforeEach
    void setUp() {
        rides = mock(RideRepository.class);
        passengers = mock(RidePassengerRepository.class);
        rabbit = mock(RabbitTemplate.class);
        sync = new RideChatSync(rides, passengers, rabbit, Clock.fixed(NOW, ZoneOffset.UTC));
    }

    private Ride ride() {
        Ride ride = mock(Ride.class);
        when(ride.getId()).thenReturn(RIDE_ID);
        when(ride.getDriverSub()).thenReturn("motorista");
        when(ride.getDriverName()).thenReturn("Ana");
        when(ride.getOriginCity()).thenReturn("Campinas");
        when(ride.getDestinationCity()).thenReturn("Santos");
        when(ride.getDepartureDate()).thenReturn(LocalDateTime.of(2026, 12, 7, 8, 0));
        when(ride.getStatus()).thenReturn(RideStatus.PLANNED);
        return ride;
    }

    @Test
    @DisplayName("Aceite/cancelamento envia o snapshot da carona para o exchange do chat")
    void enviaSnapshot() {
        Ride ride = ride();
        when(rides.findById(RIDE_ID)).thenReturn(Optional.of(ride));
        when(passengers.findByRideIdAndDeletedAtIsNull(RIDE_ID)).thenReturn(List.of());

        sync.sync(RIDE_ID);

        ArgumentCaptor<Object> captor = ArgumentCaptor.forClass(Object.class);
        verify(rabbit).convertAndSend(eq(MessagingConfig.RIDES_EXCHANGE), eq(MessagingConfig.RIDE_SYNCED), captor.capture());
        assertThat(captor.getValue()).isInstanceOf(RideChatSnapshot.class);
        RideChatSnapshot snapshot = (RideChatSnapshot) captor.getValue();
        assertThat(snapshot.rideId()).isEqualTo(RIDE_ID.toString());
        assertThat(snapshot.name()).isEqualTo("Campinas → Santos · 07/12");
    }

    @Test
    @DisplayName("Falha do broker só gera log: o chat não impede a reserva e o erro não propaga")
    void falhaDoBrokerNaoPropaga(CapturedOutput output) {
        Ride ride = ride();
        when(rides.findById(RIDE_ID)).thenReturn(Optional.of(ride));
        when(passengers.findByRideIdAndDeletedAtIsNull(RIDE_ID)).thenReturn(List.of());
        doThrow(new AmqpException("broker fora do ar"))
                .when(rabbit).convertAndSend(anyString(), anyString(), any(Object.class));

        assertThatCode(() -> sync.sync(RIDE_ID)).doesNotThrowAnyException();

        assertThat(output)
                .contains("Grupo do chat da carona " + RIDE_ID + " não sincronizado")
                .contains("broker fora do ar");
    }
}
