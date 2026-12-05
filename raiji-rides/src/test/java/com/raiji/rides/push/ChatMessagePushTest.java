package com.raiji.rides.push;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;

class ChatMessagePushTest {

    private PushService push;
    private ChatMessagePush listener;

    @BeforeEach
    void setUp() {
        push = mock(PushService.class);
        listener = new ChatMessagePush(push);
    }

    @Test
    @DisplayName("Mensagem vira push para os destinatários, sem o remetente e sem duplicados")
    void enviaParaDestinatarios() {
        listener.onMessage(new ChatMessagePush.ChatMessageCreated(
                "conv-1", "autor", "Ana", "Oi", Arrays.asList("autor", null, "p1", "p2", "p1")));

        ArgumentCaptor<PushMessage> captor = ArgumentCaptor.forClass(PushMessage.class);
        verify(push).send(eq(List.of("p1", "p2")), captor.capture());

        PushMessage message = captor.getValue();
        assertThat(message.title()).isEqualTo("Ana");
        assertThat(message.body()).isEqualTo("Oi");
        assertThat(message.data())
                .containsEntry("type", "chat")
                .containsEntry("conversationId", "conv-1");
    }

    @Test
    @DisplayName("Título e texto vazios viram o texto padrão do push")
    void usaTextosPadrao() {
        listener.onMessage(new ChatMessagePush.ChatMessageCreated(
                "conv-2", "autor", "  ", null, List.of("p1")));

        ArgumentCaptor<PushMessage> captor = ArgumentCaptor.forClass(PushMessage.class);
        verify(push).send(eq(List.of("p1")), captor.capture());
        assertThat(captor.getValue().title()).isEqualTo("Nova mensagem");
        assertThat(captor.getValue().body()).isEqualTo("Nova mensagem");
    }

    @Test
    @DisplayName("No máximo 50 destinatários por evento")
    void limitaDestinatarios() {
        List<String> muitos = new ArrayList<>();
        for (int i = 0; i < 60; i++) {
            muitos.add("p" + i);
        }

        listener.onMessage(new ChatMessagePush.ChatMessageCreated(
                "conv-3", "autor", "Grupo", "Oi", muitos));

        @SuppressWarnings("unchecked")
        ArgumentCaptor<List<String>> captor = ArgumentCaptor.forClass(List.class);
        verify(push).send(captor.capture(), org.mockito.ArgumentMatchers.any(PushMessage.class));
        assertThat(captor.getValue()).hasSize(50).startsWith("p0").endsWith("p49");
    }

    @Test
    @DisplayName("Sem destinatários ou sem conversa, nenhum push é enviado")
    void ignoraEventoSemDestino() {
        listener.onMessage(new ChatMessagePush.ChatMessageCreated(
                null, "autor", "Ana", "Oi", List.of("p1")));
        listener.onMessage(new ChatMessagePush.ChatMessageCreated(
                "conv-4", "autor", "Ana", "Oi", List.of()));
        listener.onMessage(new ChatMessagePush.ChatMessageCreated(
                "conv-4", "autor", "Ana", "Oi", null));

        verifyNoInteractions(push);
    }
}
