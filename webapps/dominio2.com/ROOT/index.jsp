<%@ page contentType="text/plain; charset=UTF-8" pageEncoding="UTF-8" session="false" %><%
    String reqHost = request.getServerName();
    application.log("[dominio2.com/ROOT] Peticion atendida para Host=" + reqHost + " URI=" + request.getRequestURI());
    System.out.println("[swallowOutput][dominio2.com/ROOT] System.out capturado para Host=" + reqHost);
%>Dominio: dominio2.com | Contexto: ROOT (/) | Host recibido: <%= reqHost %> | Java: <%= System.getProperty("java.version") %>
