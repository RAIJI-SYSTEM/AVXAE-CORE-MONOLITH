package com.raiji.users.company;

/**
 * OWNER (dono; pode haver mais de um): edita a empresa, muda papéis, remove gestores e exclui a empresa.
 * MEMBER (gestor): convida, faz pedidos e paga. Todos fazem pedidos em nome da empresa.
 */
public enum MemberRole { OWNER, MEMBER }
